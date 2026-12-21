///|
/// Return the exact published change, failing for any other publication.
fn exact_transition_change(
  transition : TextSyncTransition,
) -> @text_change.ChangeSet raise {
  match transition.publication() {
    Exact(changes) => changes
    SnapshotRequired => fail("warm transition unexpectedly required a snapshot")
    Unavailable(_) => fail("warm transition was unexpectedly unavailable")
  }
}

///|
/// The exact change must transform the text at `version_before` into the text
/// at `version_after`, in UTF-16 code units, with no snapshot diffing.
fn assert_change_reproduces(
  changes : @text_change.ChangeSet,
  before : String,
  after : String,
) -> Unit raise {
  assert_eq(changes.old_length, before.length())
  assert_eq(changes.new_length, after.length())
  assert_eq(changes.apply(before), after)
}

///|
fn transition_edits(
  changes : @text_change.ChangeSet,
) -> Array[@text_change.Edit] {
  changes.iter().collect()
}

///|
/// Build a receiver that already holds `source`'s text and return the version
/// it was synchronized at.
fn synced_receiver(source : TextState, name : String) -> (TextState, Version) {
  let receiver = try! TextState::new(name)
  ignore(try! receiver.sync().apply(try! source.sync().export_all()))
  (receiver, receiver.version())
}

///|
test "transition exact insert exposes a UTF-16 change set and finishes report" {
  let source = try! TextState::new("transition-source")
  try! source.insert(Pos::at(0), "A")
  let message = try! source.sync().export_all()
  let receiver = try! TextState::new("transition-receiver")
  let before = receiver.version()

  let transition = try! receiver.sync().apply_transition(message)

  assert_eq(transition.version_before(), before)
  assert_eq(transition.version_after(), receiver.version())
  let changes = exact_transition_change(transition)
  assert_eq(
    changes,
    try! @text_change.ChangeSet::insert(old_length=0, at=0, text="A"),
  )
  let report = try! transition.report()
  assert_eq(report.applied_operations(), 1)
  assert_eq(report.duplicate_operations(), 0)
  assert_eq(report.pending_operations(), 0)
}

///|
/// A typed run is one normalized insertion in base coordinates.
test "transition exact batch normalizes a sequential insert run" {
  let source = try! TextState::new("transition-batch-source")
  try! source.insert(Pos::at(0), "AB")
  let receiver = try! TextState::new("transition-batch-receiver")

  let transition = try! receiver
    .sync()
    .apply_transition(try! source.sync().export_all())

  let changes = exact_transition_change(transition)
  assert_eq(transition_edits(changes), [{ start: 0, end: 0, text: "AB", }])
  assert_change_reproduces(changes, "", "AB")
  ignore(try! transition.report())
}

///|
test "transition exact delete exposes a UTF-16 range" {
  let source = try! TextState::new("transition-delete-source")
  try! source.insert(Pos::at(0), "A")
  let (receiver, receiver_version) = synced_receiver(
    source, "transition-delete-receiver",
  )
  try! source.delete(Pos::at(0))

  let transition = try! receiver
    .sync()
    .apply_transition(try! source.sync().export_since(receiver_version))

  assert_eq(
    exact_transition_change(transition),
    try! @text_change.ChangeSet::delete(old_length=1, start=0, end=1),
  )
  ignore(try! transition.report())
}

///|
/// Surrogate pairs occupy two UTF-16 code units in published coordinates.
test "transition exact edits around surrogate pairs use UTF-16 offsets" {
  let source = try! TextState::new("transition-surrogate-source")
  try! source.insert(Pos::at(0), "a😀b漢🚀")
  let (receiver, receiver_version) = synced_receiver(
    source, "transition-surrogate-receiver",
  )
  let before = try! receiver.text()
  assert_eq(before.length(), 7)
  // Scalar 1 is 😀 at UTF-16 [1, 3); scalar 4 is 🚀 at UTF-16 [5, 7).
  try! source.delete(Pos::at(1))
  try! source.insert(Pos::at(3), "𝄞")

  let transition = try! receiver
    .sync()
    .apply_transition(try! source.sync().export_since(receiver_version))

  let changes = exact_transition_change(transition)
  assert_eq(transition_edits(changes), [
    { start: 1, end: 3, text: "", },
    { start: 5, end: 5, text: "𝄞", },
  ])
  assert_change_reproduces(changes, before, try! receiver.text())
  assert_eq(try! receiver.text(), "ab漢𝄞🚀")
}

///|
/// One message whose sequential edits go front-then-back must shift the back
/// edit into base coordinates; an emoji between them catches scalar offsets.
test "transition exact multi-hunk edits are expressed against the old text" {
  let source = try! TextState::new("transition-hunks-source")
  try! source.insert(Pos::at(0), "x😀yあz")
  let (receiver, receiver_version) = synced_receiver(
    source, "transition-hunks-receiver",
  )
  let before = try! receiver.text()
  // Front insertion, then a back replacement of "z" (scalar 6 after insert).
  try! source.insert(Pos::at(0), "日本")
  try! source.delete(Pos::at(6))
  try! source.insert(Pos::at(6), "Z")

  let transition = try! receiver
    .sync()
    .apply_transition(try! source.sync().export_since(receiver_version))

  let changes = exact_transition_change(transition)
  assert_eq(transition_edits(changes), [
    { start: 0, end: 0, text: "日本", },
    { start: 5, end: 6, text: "Z", },
  ])
  assert_change_reproduces(changes, before, try! receiver.text())
  assert_eq(try! receiver.text(), "日本x😀yあZ")
}

///|
/// Back-then-front and interleaved orders publish the same base-coordinate
/// shape as a front-then-back order.
test "transition exact multi-hunk edits are order independent" {
  let orders : Array[Array[Int32]] = [
    [0, 1, 2],
    [2, 1, 0],
    [1, 2, 0],
    [0, 2, 1],
  ]
  for order in orders {
    let source = try! TextState::new("transition-order-source")
    try! source.insert(Pos::at(0), "a😀b😀c")
    let (receiver, receiver_version) = synced_receiver(
      source, "transition-order-receiver",
    )
    let before = try! receiver.text()
    // Hunk 0 edits "a", hunk 1 edits "b", hunk 2 edits "c". Each insertion
    // goes immediately after its target letter, located by scanning.
    for hunk in order {
      let target = ["a", "b", "c"][hunk]
      let text = try! source.text()
      let chars = text.to_array()
      let mut position = 0
      for index = 0; index < chars.length(); index = index + 1 {
        if chars[index].to_string() == target {
          position = index + 1
        }
      }
      try! source.insert(Pos::at(position), "🚀")
    }

    let transition = try! receiver
      .sync()
      .apply_transition(try! source.sync().export_since(receiver_version))

    let changes = exact_transition_change(transition)
    assert_eq(transition_edits(changes), [
      { start: 1, end: 1, text: "🚀", },
      { start: 4, end: 4, text: "🚀", },
      { start: 7, end: 7, text: "🚀", },
    ])
    assert_change_reproduces(changes, before, try! receiver.text())
  }
}

///|
/// A remote undo revives deleted text with an exact insertion.
test "transition exact remote undelete exposes a visible insertion" {
  let source = try! TextState::new("transition-undelete-source")
  let source_undo = @undo.UndoManager::new("transition-undelete-source")
  try! source.insert_and_record(Pos::at(0), "A", source_undo, timestamp_ms=0)
  try! source.delete_and_record(Pos::at(0), source_undo, timestamp_ms=1000)
  let (receiver, receiver_version) = synced_receiver(
    source, "transition-undelete-receiver",
  )
  assert_eq(try! receiver.text(), "")
  assert_true(try! source_undo.undo(source))

  let transition = try! receiver
    .sync()
    .apply_transition(try! source.sync().export_since(receiver_version))
  assert_eq(transition.version_before(), receiver_version)
  assert_eq(transition.version_after(), receiver.version())
  let changes = exact_transition_change(transition)
  assert_eq(
    changes,
    try! @text_change.ChangeSet::insert(old_length=0, at=0, text="A"),
  )
  let report = try! transition.report()
  assert_eq(report.applied_operations(), 1)
  assert_eq(report.duplicate_operations(), 0)
  assert_eq(report.pending_operations(), 0)
}

///|
/// A losing remote LWW delete advances the version but changes no visible text,
/// so its exact change is empty over the full current length.
test "transition exact losing LWW delete publishes an empty change" {
  let source = try! TextState::new("transition-losing-delete-source")
  try! source.insert(Pos::at(0), "A😀")
  let (receiver, _) = synced_receiver(
    source, "transition-losing-delete-receiver",
  )
  let receiver_undo = @undo.UndoManager::new(
    "transition-losing-delete-receiver",
  )
  try! receiver.delete_and_record(Pos::at(0), receiver_undo, timestamp_ms=0)
  assert_true(try! receiver_undo.undo(receiver))
  assert_eq(try! receiver.text(), "A😀")
  let before_version = receiver.version()

  try! source.delete(Pos::at(0))
  let transition = try! receiver
    .sync()
    .apply_transition(try! source.sync().export_all())
  assert_eq(transition.version_before(), before_version)
  assert_true(transition.version_after() != before_version)
  assert_eq(transition.version_after(), receiver.version())
  let changes = exact_transition_change(transition)
  assert_true(changes.is_empty())
  assert_eq(changes, try! @text_change.ChangeSet::empty(3))
  let report = try! transition.report()
  assert_eq(report.applied_operations(), 1)
  assert_eq(report.duplicate_operations(), 2)
  assert_eq(report.pending_operations(), 0)
  assert_eq(try! receiver.text(), "A😀")
}

///|
/// Duplicate and pending authority no-ops publish empty changes whose length
/// is the current UTF-16 length, not the scalar count.
test "transition duplicate-only and pending-only publish empty changes" {
  let source = try! TextState::new("transition-noop-source")
  try! source.insert(Pos::at(0), "😀A")
  let message = try! source.sync().export_all()
  let receiver = try! TextState::new("transition-noop-receiver")
  ignore(try! receiver.sync().apply(message))
  let duplicate = try! receiver.sync().apply_transition(message)
  assert_eq(
    exact_transition_change(duplicate),
    try! @text_change.ChangeSet::empty(3),
  )
  let duplicate_report = try! duplicate.report()
  assert_eq(duplicate_report.duplicate_operations(), 2)

  let pending_message = try! SyncMessage::from_json_string(
    "{\"schema\":2,\"format\":\"event-graph-walker/text-sync\",\"operations\":[{\"id\":{\"replica_id\":\"transition-pending\",\"sequence\":1},\"parents\":[{\"replica_id\":\"transition-pending\",\"sequence\":0}],\"kind\":\"insert\",\"content\":\"B\",\"origin_left\":null,\"origin_right\":null}],\"heads\":[{\"replica_id\":\"transition-pending\",\"sequence\":1}]}",
  )
  let pending = try! receiver.sync().apply_transition(pending_message)
  assert_eq(
    exact_transition_change(pending),
    try! @text_change.ChangeSet::empty(3),
  )
  let pending_report = try! pending.report()
  assert_eq(pending_report.applied_operations(), 0)
  assert_eq(pending_report.pending_operations(), 1)
}

///|
/// An insertion and deletion of the same text in one message cancel out.
test "transition exact cancelled edit publishes an empty change" {
  let source = try! TextState::new("transition-cancel-source")
  try! source.insert(Pos::at(0), "ab")
  let (receiver, receiver_version) = synced_receiver(
    source, "transition-cancel-receiver",
  )
  try! source.insert(Pos::at(1), "😀")
  try! source.delete(Pos::at(1))

  let transition = try! receiver
    .sync()
    .apply_transition(try! source.sync().export_since(receiver_version))

  let changes = exact_transition_change(transition)
  assert_eq(changes.old_length, 2)
  assert_eq(changes.new_length, 2)
  assert_eq(changes.apply("ab"), "ab")
  assert_true(changes.is_empty())
  assert_eq(try! receiver.text(), "ab")
}

///|
/// A dependency drain publishes every newly committed edit in one change.
test "transition dependency drain exposes one change" {
  let receiver = try! TextState::new("transition-drain-receiver")
  let child = try! SyncMessage::from_json_string(
    "{\"schema\":2,\"format\":\"event-graph-walker/text-sync\",\"operations\":[{\"id\":{\"replica_id\":\"transition-drain\",\"sequence\":1},\"parents\":[{\"replica_id\":\"transition-drain\",\"sequence\":0}],\"kind\":\"insert\",\"content\":\"B\",\"origin_left\":{\"replica_id\":\"transition-drain\",\"sequence\":0},\"origin_right\":null}],\"heads\":[{\"replica_id\":\"transition-drain\",\"sequence\":1}]}",
  )
  ignore(try! receiver.sync().apply(child))
  let parent = try! SyncMessage::from_json_string(
    "{\"schema\":2,\"format\":\"event-graph-walker/text-sync\",\"operations\":[{\"id\":{\"replica_id\":\"transition-drain\",\"sequence\":0},\"parents\":[],\"kind\":\"insert\",\"content\":\"A\",\"origin_left\":null,\"origin_right\":null}],\"heads\":[{\"replica_id\":\"transition-drain\",\"sequence\":0}]}",
  )

  let transition = try! receiver.sync().apply_transition(parent)

  assert_eq(
    exact_transition_change(transition),
    try! @text_change.ChangeSet::insert(old_length=0, at=0, text="AB"),
  )
  let report = try! transition.report()
  assert_eq(report.applied_operations(), 2)
  assert_eq(report.pending_operations(), 0)
}

///|
/// Exact changes remain complete across randomized concurrent insert/delete
/// histories, multi-operation messages and non-BMP content.
test "property: exact transition changes reproduce authority text" {
  let seeds : Array[Int32] = @quickcheck.samples(20)
  for raw_seed in seeds {
    let alice = try! TextState::new("transition-property-alice")
    let bob = try! TextState::new("transition-property-bob")
    let receiver = try! TextState::new("transition-property-receiver")
    let sources = [alice, bob]
    let alphabet = ["a", "你", "😀", "\u{0301}", "\r", "\n", "𝄞"]
    let mut state = raw_seed % 997
    if state < 0 {
      state = -state
    }
    for step = 0; step < 60; step = step + 1 {
      state = (state * 37 + 17) % 997
      let source = sources[state % sources.length()]
      // Several edits per message so one publication spans multiple hunks.
      for _ in 0..<(state % 3 + 1) {
        state = (state * 37 + 17) % 997
        let length = try! source.len()
        if state % 4 != 0 || length == 0 {
          try! source.insert(
            Pos::at(state % (length + 1)),
            alphabet[state % alphabet.length()],
          )
        } else {
          try! source.delete(Pos::at(state % length))
        }
      }
      let before = try! receiver.text()
      let transition = try! receiver
        .sync()
        .apply_transition(try! source.sync().export_all())
      assert_change_reproduces(
        exact_transition_change(transition),
        before,
        try! receiver.text(),
      )
      ignore(try! transition.report())
    }
  }
}

///|
test "admission result remains inspectable when publication is unavailable" {
  let state = TextState::new("independent-publication")
  let version = state.version()
  let report : SyncReport = {
    applied_operations: 1,
    duplicate_operations: 0,
    pending_operations: 0,
  }
  let transition = TextSyncTransition(
    version,
    version,
    Unavailable(TextError::ProjectionRecoveryRequired),
    Ok(report),
  )
  match transition.admission_result() {
    Ok(admitted) => assert_eq(admitted.applied_operations(), 1)
    Err(_) => fail("projection failure must not rewrite admission outcome")
  }
  let reported = Ok(transition.report()) catch { error => Err(error) }
  assert_true(reported is Err(TextError::ProjectionRecoveryRequired))
  let partial = TextSyncTransition(
    version,
    version,
    Exact(try! @text_change.ChangeSet::empty(0)),
    Err(TextError::Internal(detail="admission failure")),
  )
  assert_true(partial.admission_result() is Err(_))
  match partial.publication() {
    Exact(changes) => assert_true(changes.is_empty())
    _ => fail("admission failure must not rewrite exact publication")
  }
  let reported = Ok(partial.report()) catch { error => Err(error) }
  assert_true(reported is Err(TextError::Internal(_)))
}

///|
/// SnapshotRequired keeps the admission report: the caller re-reads the text.
test "snapshot-required publication still reports admission" {
  let state = TextState::new("snapshot-required-publication")
  let version = state.version()
  let transition = TextSyncTransition(
    version,
    version,
    SnapshotRequired,
    Ok({
      applied_operations: 2,
      duplicate_operations: 0,
      pending_operations: 0,
    }),
  )
  assert_true(transition.publication() is SnapshotRequired)
  assert_eq((try! transition.report()).applied_operations(), 2)
}

///|
/// Hiding and re-showing the same text in one message restores it exactly,
/// so the published change is empty rather than an identity replacement.
test "transition exact delete then restore publishes an empty change" {
  let source = try! TextState::new("transition-restore-source")
  let source_undo = @undo.UndoManager::new("transition-restore-source")
  try! source.insert(Pos::at(0), "A😀b")
  let (receiver, receiver_version) = synced_receiver(
    source, "transition-restore-receiver",
  )
  try! source.delete_and_record(Pos::at(1), source_undo, timestamp_ms=0)
  assert_true(try! source_undo.undo(source))
  assert_eq(try! source.text(), "A😀b")

  let transition = try! receiver
    .sync()
    .apply_transition(try! source.sync().export_since(receiver_version))

  assert_eq(
    exact_transition_change(transition),
    try! @text_change.ChangeSet::empty(4),
  )
  assert_eq(try! receiver.text(), "A😀b")
}

///|
/// When another edit intervenes between hiding and re-showing an item in one
/// message, the pair does not cancel, and the published change still applies
/// cleanly to the exact resulting text.
test "transition exact delete, other edit, then restore preserves exact text" {
  let source = try! TextState::new("transition-intervening-restore-source")
  let source_undo = @undo.UndoManager::new(
    "transition-intervening-restore-source",
  )
  try! source.insert(Pos::at(0), "A😀b")
  let (receiver, receiver_version) = synced_receiver(
    source, "transition-intervening-restore-receiver",
  )
  try! source.delete_and_record(Pos::at(1), source_undo, timestamp_ms=0)
  try! source.insert(Pos::at(2), "!")
  assert_true(try! source_undo.undo(source))
  assert_eq(try! source.text(), "A😀b!")

  let transition = try! receiver
    .sync()
    .apply_transition(try! source.sync().export_since(receiver_version))
  let changes = exact_transition_change(transition)

  assert_eq(changes.old_length, 4)
  assert_eq(try! changes.apply("A😀b"), "A😀b!")
  assert_eq(
    changes,
    try! @text_change.ChangeSet(source="A😀b", edits=[
      { start: 1, end: 3, text: "😀", },
      { start: 4, end: 4, text: "!", },
    ]),
  )
  assert_eq(try! receiver.text(), "A😀b!")
}
