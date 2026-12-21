///|
/// Exact keeps the index the collected edit stream is proven against, and the
/// UTF-16 length that stream starts from; snapshot fallback owns neither.
priv enum ProjectionCandidate {
  Exact(IndexedState, old_length~ : Int32)
  SnapshotRequired
}

///|
/// Internal settlement of one projection. Exact carries the UTF-16 length the
/// collected sequential edits start from.
priv enum ProjectionSettlement {
  Exact(old_length~ : Int32)
  SnapshotRequired
  Unavailable(DocumentError)
}

///|
priv struct ProjectionWorkspace {
  mut candidate : ProjectionCandidate
}

///|
fn ProjectionWorkspace::ProjectionWorkspace(
  snapshot : ProjectionIndex?,
) -> ProjectionWorkspace {
  let candidate = match snapshot {
    Some(index) =>
      ProjectionCandidate::Exact(
        IndexedState::from_snapshot(snapshot),
        old_length=index.locator.rank_utf16_span(index.locator.rank_root),
      )
    None => ProjectionCandidate::SnapshotRequired
  }
  { candidate, }
}

///|
/// Apply a complete committed prefix without changing its change application boundary.
/// Fresh right-child chains defer locator splices while their sequential ranks
/// are known from the insertion run. Flush before branching or visibility changes.
/// Consecutive visible insertions are written to the OrderTree once.
/// Adjacent deletions advance locator weights immediately but remove their
/// whole visible interval from the OrderTree together, in either direction.
/// Edits are reported to `changes` in sequential UTF-16 coordinates.
fn ProjectionWorkspace::project_all(
  self : ProjectionWorkspace,
  tree : @fugue.FugueTree[String],
  operations : ArrayView[@core.Op],
  causal_graph : @causal_graph.CausalGraph,
  changes : TextChangeCollector?,
) -> Unit raise DocumentError {
  let indexed = match self.candidate {
    Exact(indexed, ..) => indexed
    SnapshotRequired => {
      match changes {
        Some(changes) => changes.valid = false
        None => ()
      }
      for operation in operations {
        apply_projection(tree, operation, causal_graph)
      }
      return
    }
  }
  let mut pending : ProjectionInsertRun? = None
  let mut deleted : (Int32, Int32)? = None
  for operation in operations {
    if self.candidate is SnapshotRequired {
      apply_projection(tree, operation, causal_graph)
      continue
    }
    // Visibility operations mutate the buffered Fugue items themselves.
    // Publish the insertion while those items still have their original state.
    if !(operation.content() is @core.Insert(_)) {
      match pending {
        Some(run) => {
          indexed.flush_projection_run(run)
          pending = None
        }
        None => ()
      }
    }
    let change = apply_projection_with_visible_change(
      tree, operation, causal_graph,
    )
    if @fugue_projection.is_became_hidden(change) {
      let lv = @fugue_projection.visibility_identity(change)
      match indexed.lv_to_position(tree, lv.0) {
        Some(position) => {
          match changes {
            Some(changes) =>
              changes.delete(
                indexed.utf16_at(position),
                indexed.utf16_at(position + 1),
                tree.get(lv).unwrap().content,
              )
            None => ()
          }
          let next_deleted = match deleted {
            Some((start, end)) if position == start => Some((start, end + 1))
            Some((start, end)) if position + 1 == start => Some((position, end))
            _ => {
              if !indexed.flush_projection_deletes(deleted) {
                self.candidate = SnapshotRequired
                continue
              }
              Some((position, position + 1))
            }
          }
          if indexed.ready.unwrap().locator.hide(lv.0) {
            deleted = next_deleted
          } else {
            self.candidate = SnapshotRequired
          }
        }
        None => self.candidate = SnapshotRequired
      }
    } else if @fugue_projection.is_became_visible(change) {
      if !indexed.flush_projection_deletes(deleted) {
        self.candidate = SnapshotRequired
        continue
      }
      deleted = None
      let lv = @fugue_projection.visibility_identity(change)
      let item = tree.get(lv)
      let fresh = !indexed.ready.unwrap().locator.contains(lv.0)
      match (pending, item) {
        (Some(run), Some(item)) if run.can_chain &&
          fresh &&
          !run.text.is_empty() &&
          !item.content.is_empty() &&
          lv.0 == run.start_lv + run.count &&
          item.parent == Some(@fugue.Lv(lv.0 - 1)) &&
          item.side is @fugue.Right => {
          match changes {
            Some(changes) => changes.insert(run.utf16_end, item.content)
            None => ()
          }
          run.chain.push(item)
          run.text.write_string(item.content)
          run.count += 1
          run.utf16_end += item.content.length()
          continue
        }
        _ => ()
      }
      match pending {
        Some(run) => {
          indexed.ready.unwrap().locator.add_right_chain(run.chain)
          run.chain.clear()
        }
        None => ()
      }
      match (tree.get(lv), indexed.locate_visible(tree, lv.0)) {
        (Some(item), Some(position)) => {
          let utf16_position = match changes {
            Some(changes) => {
              let offset = match pending {
                Some(run) if run.position + run.count == position =>
                  run.utf16_end
                _ => indexed.utf16_at(position)
              }
              changes.insert(offset, item.content)
              offset
            }
            None => 0
          }
          match pending {
            Some(run) if !run.text.is_empty() &&
              !item.content.is_empty() &&
              run.position + run.count == position &&
              run.start_lv + run.count == lv.0 => {
              run.text.write_string(item.content)
              run.count = run.count + 1
              run.utf16_end = utf16_position + item.content.length()
              run.can_chain = fresh
            }
            _ => {
              match pending {
                Some(run) => indexed.flush_projection_run(run)
                None => ()
              }
              let text = StringBuilder()
              text.write_string(item.content)
              pending = Some({
                position,
                start_lv: lv.0,
                count: 1,
                text,
                utf16_end: utf16_position + item.content.length(),
                can_chain: fresh,
                chain: [],
              })
            }
          }
        }
        _ => {
          self.candidate = SnapshotRequired
          pending = None
        }
      }
    }
  }
  if self.candidate is Exact(_, ..) {
    match pending {
      Some(run) => indexed.flush_projection_run(run)
      None => ()
    }
    if !indexed.flush_projection_deletes(deleted) {
      self.candidate = SnapshotRequired
    }
  }
  if self.candidate is SnapshotRequired {
    match changes {
      Some(changes) => changes.valid = false
      None => ()
    }
  }
}

///|
priv struct ProjectionInsertRun {
  position : Int32
  start_lv : Int32
  mut count : Int32
  text : StringBuilder
  mut utf16_end : Int32
  mut can_chain : Bool
  chain : Array[@fugue.Item[String]]
}

///|
/// Locator visibility already reflects these sequential deletions. The cache
/// still has the original interval until this publication-local buffer flushes.
fn IndexedState::flush_projection_deletes(
  self : IndexedState,
  deleted : (Int32, Int32)?,
) -> Bool {
  match deleted {
    None => true
    Some((start, end)) => {
      let cache = self.ready.unwrap().cache
      let before = cache.span()
      cache.delete_range(start, end)
      cache.span() == before - (end - start)
    }
  }
}

///|
fn IndexedState::flush_projection_run(
  self : IndexedState,
  run : ProjectionInsertRun,
) -> Unit {
  self.ready.unwrap().locator.add_right_chain(run.chain)
  match self.ready {
    Some(index) =>
      index.cache.insert_at(run.position, {
        start_lv: run.start_lv,
        text: run.text.to_string(),
        count: run.count,
      })
    None => ()
  }
}

///|
/// Own commit-time cache detachment, projection publication, and recovery.
/// A committed authority prefix is never rolled back after projection failure.
fn ProjectionWorkspace::commit_and_project(
  doc : Document,
  action : @oplog.ApplyChanges,
) -> DocumentChanges raise DocumentError {
  // The publication is this change's only edit stream; an open editor text
  // change could not observe it.
  if doc.text_changes is Some(_) {
    abort("structural changes applied inside an open text change")
  }
  let detached = doc.indexed_state.take_cache()
  doc.observe_apply_changes()
  let outcome = doc.apply_changes_for_document(action) catch {
    error => {
      doc.indexed_state.restore_cache(detached)
      raise DocumentError::OpLog(error)
    }
  }
  doc.indexed_state.restore_cache(detached)
  let changes = TextChangeCollector::new()
  let publication = match doc.project_accepted(Some(changes)) {
    Exact(old_length~) => {
      // Exact settlement always leaves its own collector valid.
      let edits = changes.finish().unwrap()
      ProjectionPublication::Exact(
        change_set_from_sequential(old_length, edits[:]),
      )
    }
    SnapshotRequired => ProjectionPublication::SnapshotRequired
    Unavailable(error) => ProjectionPublication::Unavailable(error)
  }
  { outcome, publication, }
}

///|
/// One settlement path for both explicit advancement and immediate receive.
/// Visible changes are reported to `changes` in sequential UTF-16 coordinates.
fn Document::project_accepted(
  doc : Document,
  changes : TextChangeCollector?,
) -> ProjectionSettlement raise DocumentError {
  doc.ensure_projection_ready()
  let graph = doc.oplog.causal_graph()
  let missing = graph.unprojected_ranges(doc.view.version)
  let committed : Array[@core.Op] = []
  for lv in missing.iter_units() {
    match doc.oplog.get_op(lv) {
      Some(op) => committed.push(op)
      None => {
        let error = DocumentError::OpLog(
          @oplog.OpLogError::MissingLocalVersion(lv~),
        )
        doc.invalidate_projection(error)
        return Unavailable(error)
      }
    }
  }
  if committed.is_empty() {
    doc.cursor = None
    // Nothing becomes visible; the index answers the unchanged length.
    return Exact(old_length=doc.utf16_len())
  }
  let detached = doc.indexed_state.take_cache()
  // Authority has advanced: the old derived state must never become readable.
  doc.invalidate_cache()
  doc.cursor = None
  let workspace = ProjectionWorkspace(detached)
  try doc.project_remote_ops(committed[:], workspace, changes) catch {
    error => {
      doc.invalidate_projection(error)
      Unavailable(error)
    }
  } noraise {
    _ => {
      let settlement = match workspace.candidate {
        Exact(indexed, old_length~) => {
          doc.indexed_state.restore_cache(indexed.take_cache())
          ProjectionSettlement::Exact(old_length~)
        }
        SnapshotRequired => ProjectionSettlement::SnapshotRequired
      }
      let frontier = doc.get_frontier()
      doc.view.version.advance(graph, missing)
      doc.view.frontier = frontier
      settlement
    }
  }
}
