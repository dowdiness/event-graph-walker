///| Projection-owned, sequential UTF-16 edits. No snapshot diffing.

///|
priv struct PendingTextEdit {
  mut start : Int32
  mut end : Int32
  mut first : String
  mut rest : StringBuilder?
  prepended : Array[String]
  mut inserted_length : Int32
  // Deleted text, so a hunk that restores exactly what it removed (a hide
  // and re-show in one change) publishes nothing.
  deleted_before : Array[String]
  deleted_after : Array[String]
}

///|
priv struct TextChangeCollector {
  edits : Array[@text_change.Edit]
  mut pending : PendingTextEdit?
  mut valid : Bool
}

///|
fn TextChangeCollector::new() -> TextChangeCollector {
  { edits: [], pending: None, valid: true, }
}

///|
/// The sequential stream, or None once any step could not be proven exact.
fn TextChangeCollector::finish(
  self : TextChangeCollector,
) -> Array[@text_change.Edit]? {
  if !self.valid {
    return None
  }
  self.flush()
  Some(self.edits)
}

///|
/// Append an already-finished sequential stream after this one.
fn TextChangeCollector::append_finished(
  self : TextChangeCollector,
  edits : Array[@text_change.Edit],
) -> Unit {
  self.flush()
  for edit in edits {
    self.edits.push(edit)
  }
}

///|
fn TextChangeCollector::flush(self : TextChangeCollector) -> Unit {
  match self.pending {
    Some(edit) => {
      let text = if edit.inserted_length == 0 {
        ""
      } else if edit.prepended.is_empty() {
        match edit.rest {
          Some(builder) => builder.to_string()
          None => edit.first
        }
      } else {
        let builder = StringBuilder(capacity=edit.inserted_length)
        for chunk in edit.prepended.rev_iter() {
          builder.write_string(chunk)
        }
        match edit.rest {
          Some(rest) => builder.write_string(rest.to_string())
          None => builder.write_string(edit.first)
        }
        builder.to_string()
      }
      if !(edit.inserted_length > 0 &&
        edit.inserted_length == edit.end - edit.start &&
        text == edit.deleted_text()) {
        self.edits.push({ start: edit.start, end: edit.end, text, })
      }
    }
    None => ()
  }
  self.pending = None
}

///|
fn PendingTextEdit::deleted_text(self : PendingTextEdit) -> String {
  let builder = StringBuilder(capacity=self.end - self.start)
  for chunk in self.deleted_before.rev_iter() {
    builder.write_string(chunk)
  }
  for chunk in self.deleted_after {
    builder.write_string(chunk)
  }
  builder.to_string()
}

///|
fn TextChangeCollector::insert(
  self : TextChangeCollector,
  position : Int32,
  text : String,
) -> Unit {
  match self.pending {
    Some(edit) if position == edit.start + edit.inserted_length => {
      if edit.inserted_length == 0 {
        edit.first = text
      } else {
        match edit.rest {
          Some(builder) => builder.write_string(text)
          None => {
            let builder = StringBuilder(
              capacity=edit.first.length() + text.length(),
            )
            builder.write_string(edit.first)
            builder.write_string(text)
            edit.rest = Some(builder)
          }
        }
      }
      edit.inserted_length += text.length()
    }
    Some(edit) if position == edit.start => {
      edit.prepended.push(text)
      edit.inserted_length += text.length()
    }
    _ => {
      self.flush()
      self.pending = Some({
        start: position,
        end: position,
        first: text,
        rest: None,
        prepended: [],
        inserted_length: text.length(),
        deleted_before: [],
        deleted_after: [],
      })
    }
  }
}

///|
fn TextChangeCollector::delete(
  self : TextChangeCollector,
  start : Int32,
  end : Int32,
  text : String,
) -> Unit {
  match self.pending {
    Some(edit) if edit.inserted_length == 0 && start == edit.start => {
      edit.end += end - start
      edit.deleted_after.push(text)
    }
    Some(edit) if edit.inserted_length == 0 && end == edit.start => {
      edit.start = start
      edit.deleted_before.push(text)
    }
    _ => {
      self.flush()
      self.pending = Some({
        start,
        end,
        first: "",
        rest: None,
        prepended: [],
        inserted_length: 0,
        deleted_before: [],
        deleted_after: [text],
      })
    }
  }
}

///|
/// Internal synchronous publication boundary, owned by the editor facade.
pub fn Document::begin_text_change(self : Document) -> Unit raise DocumentError {
  self.ensure_projection_ready()
  ignore(self.indexed_state.ensure(self.tree))
  if self.text_changes is Some(_) {
    abort("nested text change publication")
  }
  self.text_changes = Some(TextChangeCollector::new())
}

///|
/// None invalidates the consumer; it never requests a snapshot fallback.
pub fn Document::finish_text_change(
  self : Document,
) -> Array[@text_change.Edit]? {
  let collector = self.text_changes.unwrap()
  self.text_changes = None
  collector.finish()
}

///|
fn Document::invalidate_text_change(self : Document) -> Unit {
  match self.text_changes {
    Some(collector) => collector.valid = false
    None => ()
  }
}

///|
/// Derive the base-coordinate `ChangeSet` of a sequential UTF-16 edit stream,
/// where each edit addresses the text produced by the edits before it.
/// Purely right-to-left or left-to-right nonoverlapping streams map directly
/// onto sections; any other order composes the edits one at a time.
pub fn change_set_from_sequential(
  old_length : Int32,
  edits : ArrayView[@text_change.Edit],
) -> @text_change.ChangeSet {
  match edits {
    [] => try! @text_change.ChangeSet::empty(old_length)
    [edit] =>
      try! @text_change.ChangeSet::replace(
        old_length~,
        start=edit.start,
        end=edit.end,
        text=edit.text,
      )
    _ =>
      match sequential_sections(old_length, edits) {
        Some(sections) =>
          try! @text_change.ChangeSet::from_sections(sections[:])
        None => {
          let mut changes = try! @text_change.ChangeSet::empty(old_length)
          for edit in edits {
            let step = try! @text_change.ChangeSet::replace(
              old_length=changes.new_length,
              start=edit.start,
              end=edit.end,
              text=edit.text,
            )
            changes = try! changes.compose(step)
          }
          changes
        }
      }
  }
}

///|
/// Sections for a monotone stream, or None when the edits interleave.
/// Checking starts alone is insufficient: a later range may overlap an
/// earlier replacement, so each edit is checked against its neighbour's extent.
fn sequential_sections(
  old_length : Int32,
  edits : ArrayView[@text_change.Edit],
) -> Array[@text_change.Section]? {
  let sections : Array[@text_change.Section] = Array(
    capacity=edits.length() * 2 + 1,
  )
  // Right-to-left: each edit ends at or before the previous start, so its
  // coordinates are already base coordinates.
  let mut boundary = old_length
  let mut descending = true
  for edit in edits {
    if edit.end > boundary {
      descending = false
      break
    }
    boundary = edit.start
  }
  if descending {
    let mut position = 0
    for edit in edits.rev_iter() {
      if edit.start > position {
        sections.push(Keep(edit.start - position))
      }
      sections.push(Replace(edit.end - edit.start, edit.text))
      position = edit.end
    }
    if old_length > position {
      sections.push(Keep(old_length - position))
    }
    return Some(sections)
  }
  // Left-to-right: each edit starts at or after the previous inserted text,
  // so its base coordinates are shifted by the accumulated length delta.
  let mut position = 0
  let mut delta = 0
  let mut current_end = 0
  for edit in edits {
    if edit.start < current_end {
      return None
    }
    let start = edit.start - delta
    if start > position {
      sections.push(Keep(start - position))
    }
    sections.push(Replace(edit.end - edit.start, edit.text))
    position = edit.end - delta
    delta += edit.text.length() - (edit.end - edit.start)
    current_end = edit.start + edit.text.length()
  }
  if old_length > position {
    sections.push(Keep(old_length - position))
  }
  Some(sections)
}
