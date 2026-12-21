///|
/// A peer's whole history as one message: the peer typed `text` at 0.
fn peer_message(peer : String, text : String) -> @text.SyncMessage raise {
  let writer = @text.Editor(peer)
  ignore(writer.edit(writer.version(), { start: 0, end: 0, text, }))
  writer.export_since(@text.Version::empty())
}

///|
test "Editor apply_transition publishes a remote change immediately" {
  let editor = @text.Editor("local")
  let before = editor.version()
  let transition = editor.apply_transition(peer_message("peer", "ab"))
  guard transition.publication() is Exact(changes) else {
    fail("expected an exact publication")
  }
  assert_eq(changes.apply(""), "ab")
  assert_eq(transition.version_before(), before)
  assert_eq(transition.version_after(), editor.version())
  assert_eq(editor.version(), editor.history_version())
  assert_eq(editor.snapshot().text, "ab")
  assert_true(transition.admission_result() is Ok(_))
}

///|
test "Editor apply_transition uses supplied limits for one call only" {
  let editor = @text.Editor("local")
  let message = peer_message("peer", "abc")
  let tight = @sync.Limits(max_decoded_operations=1)
  let rejected = try {
    ignore(editor.apply_transition(message, limits=tight))
    false
  } catch {
    @text.TextError::SyncFailed(_) => true
    _ => false
  }
  assert_true(rejected)
  assert_eq(editor.snapshot().text, "")
  // The default limits still apply to the next call.
  ignore(editor.apply_transition(message))
  assert_eq(editor.snapshot().text, "abc")
}

///|
test "Editor apply_transition closes the undo group only on a visible change" {
  let editor = @text.Editor("local")
  ignore(editor.edit(editor.version(), { start: 0, end: 0, text: "A", }))
  // A visible remote insertion is a barrier: the next joined edit starts its
  // own group.
  ignore(editor.apply_transition(peer_message("peer", "x")))
  let text = editor.snapshot().text
  let at = text.length()
  ignore(
    editor.edit(
      editor.version(),
      { start: at, end: at, text: "B", },
      undo=JoinPrevious,
    ),
  )
  ignore(editor.undo())
  assert_true(editor.snapshot().text.contains("A"))
  assert_false(editor.snapshot().text.contains("B"))
  ignore(editor.undo())
  assert_false(editor.snapshot().text.contains("A"))
}

///|
test "Editor apply_transition keeps the undo group joinable across an empty change" {
  let editor = @text.Editor("local")
  ignore(editor.edit(editor.version(), { start: 0, end: 0, text: "A", }))
  let message = peer_message("peer", "x")
  ignore(editor.apply_transition(message))
  let before_b = editor.snapshot().text
  ignore(editor.edit(editor.version(), { start: 0, end: 0, text: "B", }))
  // Redelivery changes nothing visible, so the next edit may join "B".
  let duplicate = editor.apply_transition(message)
  guard duplicate.publication() is Exact(changes) else {
    fail("expected an exact publication")
  }
  assert_true(changes.is_empty())
  ignore(
    editor.edit(
      editor.version(),
      { start: 1, end: 1, text: "C", },
      undo=JoinPrevious,
    ),
  )
  assert_eq(editor.snapshot().text, "BC" + before_b)
  ignore(editor.undo())
  assert_eq(editor.snapshot().text, before_b)
}

///|
test "Editor apply_transition refuses a deferred view and leaves it usable" {
  let editor = @text.Editor("local")
  assert_true(editor.accept_remote(peer_message("peer", "x")).result is Ok(_))
  assert_true(editor.version() != editor.history_version())
  let refused = try {
    ignore(editor.apply_transition(peer_message("other", "y")))
    false
  } catch {
    @text.TextError::Internal(..) => true
    _ => false
  }
  assert_true(refused)
  assert_eq(editor.snapshot().text, "")
  assert_true(editor.advance_view() is Applied(_))
  assert_eq(editor.snapshot().text, "x")
}

///|
test "Editor export_all, causal_view and clear_undo" {
  let editor = @text.Editor("local")
  ignore(editor.edit(editor.version(), { start: 0, end: 0, text: "ab", }))
  ignore(editor.apply_transition(peer_message("peer", "x")))
  let replica = @text.Editor("replica")
  ignore(replica.apply_transition(editor.export_all()))
  assert_eq(replica.snapshot().text, editor.snapshot().text)
  assert_true(editor.causal_view().children_counts().length() > 0)
  let version = editor.version()
  assert_true(editor.can_undo())
  editor.clear_undo()
  assert_false(editor.can_undo())
  assert_false(editor.can_redo())
  assert_eq(editor.version(), version)
  assert_eq(editor.snapshot().text, replica.snapshot().text)
}
