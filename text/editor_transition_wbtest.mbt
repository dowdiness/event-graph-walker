///|
/// An editor holding one recorded, still joinable insertion of "A".
fn joinable_editor(writer : String) -> Editor {
  let editor = try! Editor(writer)
  assert_true(
    editor.edit(editor.version(), { start: 0, end: 0, text: "A", })
    is Applied(_),
  ) catch {
    _ => abort("seed edit failed")
  }
  editor
}

///|
/// A transition at the editor's current version with the given outcome.
fn settled(
  editor : Editor,
  publication : TextPublication,
  result : Result[SyncReport, TextError],
) -> TextSyncTransition {
  TextSyncTransition(editor.version(), editor.version(), publication, result)
}

///|
fn admitted() -> SyncReport {
  { applied_operations: 1, duplicate_operations: 0, pending_operations: 0, }
}

///|
/// Append "B" joined to the previous group, then undo once: the result shows
/// whether "B" joined the "A" group.
fn undo_after_joined_b(editor : Editor) -> String raise {
  let at = editor.snapshot().text.length()
  assert_true(
    editor.edit(
      editor.version(),
      { start: at, end: at, text: "B", },
      undo=JoinPrevious,
    )
    is Applied(_),
  )
  assert_true(editor.undo() is Applied(_))
  editor.snapshot().text
}

///|
test "settle_transition: SnapshotRequired closes the undo group" {
  let editor = joinable_editor("snapshot")
  let transition = editor.settle_transition(() => {
    settled(editor, SnapshotRequired, Ok(admitted()))
  })
  assert_true(transition.publication() is SnapshotRequired)
  assert_eq(undo_after_joined_b(editor), "A")
}

///|
test "settle_transition: an admission error beside an empty Exact keeps the group joinable" {
  let editor = joinable_editor("partial")
  let empty = try! @text_change.ChangeSet::empty(1)
  let transition = editor.settle_transition(() => {
    settled(editor, Exact(empty), Err(Internal(detail="admission failure")))
  })
  // The transition comes back uninspected: admission failed, publication holds.
  assert_true(transition.admission_result() is Err(Internal(_)))
  assert_true(transition.publication() is Exact(_))
  assert_eq(undo_after_joined_b(editor), "")
}

///|
test "settle_transition: Unavailable invalidates the session and still returns the transition" {
  let editor = joinable_editor("unavailable")
  let transition = editor.settle_transition(() => {
    settled(editor, Unavailable(ProjectionRecoveryRequired), Ok(admitted()))
  })
  assert_true(transition.publication() is Unavailable(_))
  assert_true(transition.admission_result() is Ok(_))
  assert_false(editor.can_undo())
  assert_true(
    editor.edit(editor.version(), { start: 0, end: 0, text: "x", })
    is Invalidated(_),
  )
  // Accepted history stays inspectable and exportable.
  ignore(editor.export_all())
  ignore(editor.causal_view())
  // An invalidated session refuses the next transition before admitting it.
  let refused = try {
    ignore(editor.settle_transition(() => abort("must not admit")))
    false
  } catch {
    ProjectionRecoveryRequired => true
    _ => false
  }
  assert_true(refused)
}

///|
test "settle_transition: raised projection recovery invalidates, other errors do not" {
  let failing = joinable_editor("recovery")
  let recovery = try {
    ignore(failing.settle_transition(() => raise ProjectionRecoveryRequired))
    false
  } catch {
    ProjectionRecoveryRequired => true
    _ => false
  }
  assert_true(recovery)
  assert_false(failing.can_undo())
  let rejecting = joinable_editor("preflight")
  let preflight = try {
    ignore(
      rejecting.settle_transition(() => {
        raise SyncFailed(@sync.Failure::InvalidContent(detail="injected"))
      }),
    )
    false
  } catch {
    SyncFailed(_) => true
    _ => false
  }
  assert_true(preflight)
  // A preflight rejection keeps the session and the joinable group.
  assert_eq(undo_after_joined_b(rejecting), "")
}

///|
test "apply_transition after reopening an invalidated session" {
  let editor = Editor("same-author")
  let imposter = Editor("same-author")
  assert_true(
    editor.edit(editor.version(), { start: 0, end: 0, text: "a", })
    is Applied(_),
  )
  assert_true(
    imposter.edit(imposter.version(), { start: 0, end: 0, text: "b", })
    is Applied(_),
  )
  assert_true(
    editor.receive(imposter.export_since(Version::empty())) is Invalidated(_),
  )
  let refused = try {
    ignore(editor.apply_transition(imposter.export_since(Version::empty())))
    false
  } catch {
    ProjectionRecoveryRequired => true
    _ => false
  }
  assert_true(refused)
  assert_eq(editor.reopen_view().text, "a")
  let peer = Editor("peer")
  assert_true(
    peer.edit(peer.version(), { start: 0, end: 0, text: "p", }) is Applied(_),
  )
  let transition = editor.apply_transition(peer.export_since(Version::empty()))
  assert_true(transition.admission_result() is Ok(_))
  assert_eq(editor.snapshot().text.length(), 2)
  assert_eq(editor.version(), editor.history_version())
}

///|
test "apply_transition holds a message with missing dependencies until they arrive" {
  let peer = Editor("peer")
  assert_true(
    peer.edit(peer.version(), { start: 0, end: 0, text: "x", }) is Applied(_),
  )
  let first = peer.version()
  assert_true(peer.edit(first, { start: 1, end: 1, text: "y", }) is Applied(_))
  let editor = joinable_editor("receiver")
  let later = editor.apply_transition(peer.export_since(first))
  guard later.publication() is Exact(changes) else {
    fail("expected an exact publication")
  }
  assert_true(changes.is_empty())
  match later.admission_result() {
    Ok(report) => assert_true(report.pending_operations() > 0)
    Err(error) => fail("pending admission failed: \{error.message()}")
  }
  assert_eq(editor.snapshot().text, "A")
  // Pending-only admission changes nothing visible: the group stays joinable.
  let all = editor.apply_transition(peer.export_since(Version::empty()))
  match all.admission_result() {
    Ok(report) => assert_eq(report.pending_operations(), 0)
    Err(error) => fail("draining admission failed: \{error.message()}")
  }
  assert_true(editor.snapshot().text.contains("xy"))
}
