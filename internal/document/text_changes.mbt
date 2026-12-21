///| Projection-owned, sequential UTF-16 edits. No snapshot diffing.

///|
/// One visibility change of one Fugue item, in UTF-16 coordinates of the text
/// produced by the events before it.
priv enum TextEvent {
  Shown(lv~ : Int32, at~ : Int32, text~ : String)
  Hidden(lv~ : Int32, start~ : Int32, end~ : Int32)
}

///|
priv struct TextChangeCollector {
  events : Array[TextEvent]
  mut valid : Bool
}

///|
fn TextChangeCollector::new() -> TextChangeCollector {
  { events: [], valid: true, }
}

///|
/// Record one event. An event that undoes the immediately preceding change of
/// the same item cancels it: nothing happened in between, so the item is back
/// where it was and the remaining events keep their coordinates.
fn TextChangeCollector::record(
  self : TextChangeCollector,
  event : TextEvent,
) -> Unit {
  match (self.events.last(), event) {
    (Some(Shown(lv=shown, ..)), Hidden(lv~, ..))
    | (Some(Hidden(lv=shown, ..)), Shown(lv~, ..)) if shown == lv =>
      ignore(self.events.pop())
    _ => self.events.push(event)
  }
}

///|
fn TextChangeCollector::insert(
  self : TextChangeCollector,
  lv : Int32,
  at : Int32,
  text : String,
) -> Unit {
  self.record(Shown(lv~, at~, text~))
}

///|
fn TextChangeCollector::delete(
  self : TextChangeCollector,
  lv : Int32,
  start : Int32,
  end : Int32,
) -> Unit {
  self.record(Hidden(lv~, start~, end~))
}

///|
/// The sequential stream, or None once any step could not be proven exact.
fn TextChangeCollector::finish(
  self : TextChangeCollector,
) -> Array[@text_change.Edit]? {
  if !self.valid {
    return None
  }
  Some(
    self.events.map(event => {
      match event {
        Shown(at~, text~, ..) => { start: at, end: at, text, }
        Hidden(start~, end~, ..) => { start, end, text: "", }
      }
    }),
  )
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
/// Adjacent steps are composed pairwise, so each level costs time linear in
/// the sections involved.
pub fn change_set_from_sequential(
  old_length : Int32,
  edits : ArrayView[@text_change.Edit],
) -> @text_change.ChangeSet {
  let mut layer : Array[@text_change.ChangeSet] = Array(capacity=edits.length())
  let mut length = old_length
  for edit in edits {
    let step = try! @text_change.ChangeSet::replace(
      old_length=length,
      start=edit.start,
      end=edit.end,
      text=edit.text,
    )
    length = step.new_length
    layer.push(step)
  }
  if layer.is_empty() {
    return try! @text_change.ChangeSet::empty(old_length)
  }
  while layer.length() > 1 {
    let next : Array[@text_change.ChangeSet] = Array(
      capacity=(layer.length() + 1) / 2,
    )
    for index = 0; index < layer.length(); index = index + 2 {
      next.push(
        if index + 1 < layer.length() {
          try! layer[index].compose(layer[index + 1])
        } else {
          layer[index]
        },
      )
    }
    layer = next
  }
  layer[0]
}
