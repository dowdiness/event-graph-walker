///| Editing session: one document, one local undo history, one change stream.
/// No independently maintained text mirror or position index lives here.

///|
pub struct TextSnapshot {
  version : Version
  text : String
}

///|
/// One applied change: `change_set()` turns the text at `before` into the text
/// at `after`, in UTF-16 code units against the text at `before`.
pub struct TextUpdate {
  before : Version
  after : Version
  origin : UpdateOrigin
  sync_report : SyncReport?
  priv changes : @text_change.ChangeSet
}

///|
/// Derived from the applied visibility changes, never from a snapshot diff.
pub fn TextUpdate::change_set(self : TextUpdate) -> @text_change.ChangeSet {
  self.changes
}

///|
#derive(Eq, Debug)
pub(all) enum UpdateOrigin {
  Local(String?)
  Remote
  Undo
  Redo
}

///|
#derive(Eq, Debug)
pub(all) enum UndoPolicy {
  NewGroup
  JoinPrevious
  NoHistory
}

///|
pub(all) suberror EditError {
  InvalidChange(@text_change.ChangeError)
  StaleVersion
  Unavailable
  Engine(TextError)
  Undo(@undo.UndoError)
}

///|
/// Displays the rejected condition and its nested cause.
pub impl Show for EditError with fn output(self, logger) {
  match self {
    InvalidChange(error) => logger.write_string("Invalid change: \{error}")
    StaleVersion =>
      logger.write_string(
        "Stale version: the edit's base is not the current view",
      )
    Unavailable =>
      logger.write_string("Editor unavailable: reopen the view before editing")
    Engine(error) => logger.write_string(error.message())
    Undo(error) => logger.write_string(error.message())
  }
}

///|
/// Rejected requests leave visible text and causal version unchanged.
/// Invalidated means the caller
/// must stop using its projection AND this session; history may have advanced.
/// Recovery/reopening is an explicit application action, never a read fallback.
pub(all) enum Edit {
  Applied(TextUpdate)
  Rejected(EditError)
  Invalidated(EditError)
}

///|
pub struct Editor {
  priv state : TextState
  priv undo_history : @undo.UndoManager
  priv mut available : Bool
  priv mut can_join : Bool
}

///|
pub fn Editor::Editor(writer : String) -> Editor raise TextError {
  let state = TextState::new(writer)
  {
    state,
    undo_history: @undo.UndoManager::new(writer),
    available: true,
    can_join: false,
  }
}

///|
pub fn Editor::snapshot(self : Editor) -> TextSnapshot raise EditError {
  if !self.available {
    raise Unavailable
  }
  let text = self.state.text() catch { error => raise Engine(error) }
  { version: self.version(), text, }
}

///|
/// The displayed editing cut, not necessarily all accepted history.
pub fn Editor::version(self : Editor) -> Version {
  Version::from_graph_version(self.state.inner.view_graph_version())
}

///|
pub fn Editor::history_version(self : Editor) -> Version {
  self.state.version()
}

///|
pub fn Editor::can_undo(self : Editor) -> Bool {
  self.available && self.undo_history.can_undo()
}

///|
pub fn Editor::can_redo(self : Editor) -> Bool {
  self.available && self.undo_history.can_redo()
}

///|
/// Export remains available after invalidation: causal history is authoritative
/// even when the materialized document can no longer be published.
pub fn Editor::export_since(
  self : Editor,
  version : Version,
) -> SyncMessage raise TextError {
  self.state.sync().export_since(version)
}

///|
fn Editor::reset_session(self : Editor, available : Bool) -> Unit {
  self.undo_history.clear()
  self.can_join = false
  self.available = available
}

///|
fn Editor::invalidate_session(self : Editor, error : EditError) -> Edit {
  self.reset_session(false)
  Invalidated(error)
}

///|
fn Editor::change(
  self : Editor,
  origin : UpdateOrigin,
  action : () -> SyncReport? raise EditError,
) -> Edit {
  if !self.available {
    return Invalidated(Unavailable)
  }
  let before = self.version()
  self.state.inner.begin_text_change() catch {
    error =>
      return self.invalidate_session(
        Engine(TextError::from_document_error(error, () => self.state.len())),
      )
  }
  let result = Ok(action()) catch { error => Err(error) }
  let changes = self.state.inner.finish_text_change()
  let after = self.version()
  match (changes, result) {
    (Some(changes), Ok(sync_report)) => {
      if origin is Remote && !changes.is_empty() {
        self.can_join = false
      }
      Applied({ before, after, origin, sync_report, changes, })
    }
    _ => {
      let error = match result {
        Ok(_) => EditError::Unavailable
        Err(error) => error
      }
      self.invalidate_session(error)
    }
  }
}

///|
/// Single-replacement convenience API. The default is a new undo group.
pub fn Editor::edit(
  self : Editor,
  expected : Version,
  edit : @text_change.Edit,
  undo~ : UndoPolicy = NewGroup,
  label? : String,
) -> Edit {
  self.edit_with(
    expected,
    length => {
      let changes = @text_change.ChangeSet::replace(
        old_length=length,
        start=edit.start,
        end=edit.end,
        text=edit.text,
      ) catch {
        error => return Err(Rejected(InvalidChange(error)))
      }
      // Normalization removes empty replacements, so the single-edit API
      // validates their supplied UTF-16 scalar boundary before discarding them.
      if edit.is_noop() {
        let boundary = self.state.inner.scalar_at_utf16(edit.start) catch {
          error =>
            return Err(
              self.invalidate_session(
                Engine(
                  TextError::from_document_error(error, () => self.state.len()),
                ),
              ),
            )
        }
        if boundary is None {
          return Err(
            Rejected(InvalidChange(InvalidBoundary(offset=edit.start))),
          )
        }
      }
      Ok(changes)
    },
    undo,
    label,
  )
}

///|
/// Validate every base-coordinate replacement before applying any of them.
/// Rejected leaves history unchanged; internal failures invalidate the session.
pub fn Editor::edit_many(
  self : Editor,
  base : Version,
  changes : @text_change.ChangeSet,
  undo~ : UndoPolicy = NewGroup,
  label? : String,
) -> Edit {
  self.edit_with(base, _ => Ok(changes), undo, label)
}

///|
fn Editor::edit_with(
  self : Editor,
  expected : Version,
  build : (Int32) -> Result[@text_change.ChangeSet, Edit],
  undo : UndoPolicy,
  label : String?,
) -> Edit {
  if !self.available {
    return Invalidated(Unavailable)
  }
  if expected != self.version() {
    return Rejected(StaleVersion)
  }
  let plans : Array[(Int32, Int32, String)] = []
  try {
    let length = self.state.inner.utf16_len()
    let changes = match build(length) {
      Ok(changes) => changes
      Err(outcome) => return outcome
    }
    if changes.old_length != length {
      return Rejected(
        InvalidChange(
          LengthMismatch(expected=length, actual=changes.old_length),
        ),
      )
    }
    for edit in changes.iter() {
      let start = self.state.inner.scalar_at_utf16(edit.start)
      let end = self.state.inner.scalar_at_utf16(edit.end)
      guard start is Some(start) else {
        return Rejected(InvalidChange(InvalidBoundary(offset=edit.start)))
      }
      guard end is Some(end) else {
        return Rejected(InvalidChange(InvalidBoundary(offset=edit.end)))
      }
      plans.push((start, end, edit.text))
    }
  } catch {
    error =>
      return self.invalidate_session(
        Engine(TextError::from_document_error(error, () => self.state.len())),
      )
  }
  self.change(Local(label), () => {
    let items : Array[@undo.UndoItem] = []
    for plan in plans.rev_iter() {
      let (start, end, text) = plan
      if undo is NoHistory {
        self.state.replace_range(Range::from_ints(start, end), text) catch {
          error => raise Engine(error)
        }
      } else {
        self.state.replace_range_collect(start, end, text, items) catch {
          error => raise Engine(error)
        }
      }
    }
    if !plans.is_empty() {
      if undo is NoHistory {
        self.can_join = false
      } else {
        self.undo_history.record_group(
          items[:],
          join=undo is JoinPrevious && self.can_join,
        )
        self.can_join = true
      }
    }
    None
  })
}

///|
pub fn Editor::undo(self : Editor) -> Edit {
  self.change(Undo, () => {
    ignore(self.undo_history.undo(self.state)) catch {
      error => raise Undo(error)
    }
    self.can_join = false
    None
  })
}

///|
pub fn Editor::redo(self : Editor) -> Edit {
  self.change(Redo, () => {
    ignore(self.undo_history.redo(self.state)) catch {
      error => raise Undo(error)
    }
    self.can_join = false
    None
  })
}

///|
/// Accept history and explicitly advance the view, including earlier hidden edits.
/// Never use this convenience operation for receipt-only native textarea input.
pub fn Editor::receive(self : Editor, message : SyncMessage) -> Edit {
  if !self.available {
    return Invalidated(Unavailable)
  }
  let admission = self.accept_remote(message)
  self.change(Remote, () => {
    self.state.inner.advance_projection() catch {
      error =>
        raise Engine(
          TextError::from_document_error(error, () => self.state.len()),
        )
    }
    match admission.result {
      Ok(report) => Some(report)
      Err(error) => raise Engine(error)
    }
  })
}

///|
/// Explicitly publish accepted history, preserving EGW selective undo.
/// A native textarea host must not call this during its editing session.
pub fn Editor::advance_view(self : Editor) -> Edit {
  self.change(Remote, () => {
    self.state.inner.advance_projection() catch {
      error =>
        raise Engine(
          TextError::from_document_error(error, () => self.state.len()),
        )
    }
    None
  })
}

///|
/// Admit a remote message and publish it in the same step: accepted history
/// and the displayed view advance together, exactly as
/// `SyncSession::apply_transition` settles them. `limits` applies to this call
/// only; without it the document's own limits apply.
///
/// The returned transition is not inspected through `report()`: admission and
/// publication stay independent for the caller. A visible change or a required
/// snapshot closes the open undo group; an empty change leaves it joinable. An
/// `Unavailable` publication invalidates the session but the transition is
/// still returned, so the caller can settle accepted progress.
///
/// Requires an available session whose view shows all accepted history: an
/// invalidated session raises `ProjectionRecoveryRequired`, and a view held
/// back by `accept_remote` raises `Internal` before admitting anything (use
/// `advance_view` or `receive` for that session).
pub fn Editor::apply_transition(
  self : Editor,
  message : SyncMessage,
  limits? : @sync.Limits,
) -> TextSyncTransition raise TextError {
  self.settle_transition(() => {
    let limits = match limits {
      Some(limits) => limits
      None => self.state.sync_limits
    }
    self.state.sync().apply_transition_with_limits(message, limits)
  })
}

///|
/// The session bookkeeping around one immediate transition `admit`.
fn Editor::settle_transition(
  self : Editor,
  admit : () -> TextSyncTransition raise TextError,
) -> TextSyncTransition raise TextError {
  if !self.available {
    raise ProjectionRecoveryRequired
  }
  if self.version() != self.history_version() {
    raise Internal(detail="apply_transition requires an integrated view")
  }
  let transition = admit() catch {
    ProjectionRecoveryRequired => {
      self.reset_session(false)
      raise ProjectionRecoveryRequired
    }
    error => raise error
  }
  match transition.publication() {
    Exact(changes) => if !changes.is_empty() { self.can_join = false }
    SnapshotRequired => self.can_join = false
    Unavailable(_) => self.reset_session(false)
  }
  transition
}

///|
/// The full accepted history as one message. Like `export_since`, it remains
/// available after invalidation.
pub fn Editor::export_all(self : Editor) -> SyncMessage raise TextError {
  self.state.sync().export_all()
}

///|
/// Read-only view of the accepted causal history, including history the
/// displayed view does not show yet.
pub fn Editor::causal_view(self : Editor) -> @history.CausalView {
  self.state.causal_view()
}

///|
/// Forget local undo and redo history. Text, versions, pending operations and
/// availability are unchanged; an invalidated session stays invalidated.
pub fn Editor::clear_undo(self : Editor) -> Unit {
  self.undo_history.clear()
  self.can_join = false
}

///|
/// In-memory progress, including partial acceptance on failure; never durability.
pub struct Admission {
  before : Version
  after : Version
  pending_operations : Int32
  result : Result[SyncReport, TextError]
}

///|
/// Always history-only, including after a projection failure.
pub fn Editor::accept_remote(self : Editor, message : SyncMessage) -> Admission {
  let before = self.history_version()
  let result = Ok(self.accept_remote_report(message)) catch {
    error => Err(error)
  }
  {
    before,
    after: self.history_version(),
    pending_operations: self.state.inner.pending_count(),
    result,
  }
}

///|
fn Editor::accept_remote_report(
  self : Editor,
  message : SyncMessage,
) -> SyncReport raise TextError {
  let limits = self.state.sync_limits
  map_sync_failure(fn() raise @sync.Failure {
    validate_message_limits(message, limits)
  })
  let outcome = self.state.inner.admit_structural_changes(
    message.structural_operations[:],
    limits.max_pending_operations(),
  ) catch {
    error => raise TextError::from_document_error(error, () => self.state.len())
  }
  match outcome {
    @oplog.ApplyChangesOutcome::Succeeded(report) =>
      {
        applied_operations: report.committed().length(),
        duplicate_operations: report.redelivery_count(),
        pending_operations: report.pending_after_count(),
      }
    @oplog.ApplyChangesOutcome::Failed(error~, ..) =>
      raise TextError::from_oplog_error(
        @oplog.OpLogError::CausalGraphError(error~),
      )
  }
}

///|
/// End the editing session's undo history and publish the complete accepted cut.
/// Hosts must explicitly establish a new native input baseline for this snapshot.
/// Also recovers an invalidated projection; accepted history is never rolled back.
pub fn Editor::reopen_view(self : Editor) -> TextSnapshot raise EditError {
  self.state.inner.integrate_projection() catch {
    error => {
      self.reset_session(false)
      raise Engine(
        TextError::from_document_error(error, () => self.state.len()),
      )
    }
  }
  self.reset_session(true)
  self.snapshot()
}

///|
pub extend UpdateOrigin with Eq::{equal, not_equal}

///|
pub extend UpdateOrigin with @debug.Debug::{to_repr}

///|
pub extend UndoPolicy with Eq::{equal, not_equal}

///|
pub extend UndoPolicy with @debug.Debug::{to_repr}
