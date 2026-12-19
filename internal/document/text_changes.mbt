///| Projection-owned, sequential UTF-16 edits. No snapshot diffing.

///|
priv struct PendingTextEdit {
  mut start : Int32
  mut end : Int32
  mut first : String
  mut rest : StringBuilder?
  prepended : Array[String]
  mut inserted_length : Int32
}

///|
priv struct TextChangeCollector {
  edits : Array[@text_change.Edit]
  mut pending : PendingTextEdit?
  mut valid : Bool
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
      self.edits.push({ start: edit.start, end: edit.end, text, })
    }
    None => ()
  }
  self.pending = None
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
      })
    }
  }
}

///|
fn TextChangeCollector::delete(
  self : TextChangeCollector,
  start : Int32,
  end : Int32,
) -> Unit {
  match self.pending {
    Some(edit) if edit.inserted_length == 0 && start == edit.start =>
      edit.end += end - start
    Some(edit) if edit.inserted_length == 0 && end == edit.start =>
      edit.start = start
    _ => {
      self.flush()
      self.pending = Some({
        start,
        end,
        first: "",
        rest: None,
        prepended: [],
        inserted_length: 0,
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
  self.text_changes = Some({ edits: [], pending: None, valid: true, })
}

///|
/// None invalidates the consumer; it never requests a snapshot fallback.
pub fn Document::finish_text_change(
  self : Document,
) -> Array[@text_change.Edit]? {
  let collector = self.text_changes.unwrap()
  self.text_changes = None
  if !collector.valid {
    return None
  }
  collector.flush()
  Some(collector.edits)
}

///|
fn Document::invalidate_text_change(self : Document) -> Unit {
  match self.text_changes {
    Some(collector) => collector.valid = false
    None => ()
  }
}
