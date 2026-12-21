///|
/// Reference derivation: compose each sequential edit in turn.
fn sequential_reference(
  old_length : Int32,
  edits : ArrayView[@text_change.Edit],
) -> @text_change.ChangeSet {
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

///|
fn apply_sequential(
  source : String,
  edits : ArrayView[@text_change.Edit],
) -> String {
  let mut text = source
  for edit in edits {
    text = text[:edit.start].to_owned() + edit.text + text[edit.end:].to_owned()
  }
  text
}

///|
test "sequential change set covers monotone, interleaved and overlapping streams" {
  let source = "ab😀cd"
  let cases : Array[Array[@text_change.Edit]] = [
    // Left-to-right, with an insertion right after a replacement.
    [
      { start: 0, end: 1, text: "X", },
      { start: 1, end: 1, text: "Y", },
      { start: 5, end: 6, text: "", },
    ],
    // Right-to-left, with a prepend at the previous start.
    [
      { start: 5, end: 6, text: "Z", },
      { start: 2, end: 4, text: "", },
      { start: 2, end: 2, text: "W", },
    ],
    // Interleaved: back, front, middle.
    [
      { start: 6, end: 6, text: "!", },
      { start: 0, end: 0, text: "あ", },
      { start: 3, end: 5, text: "🚀", },
    ],
    // A later range overlapping an earlier replacement's inserted text.
    [{ start: 1, end: 2, text: "QQ", }, { start: 2, end: 5, text: "", }],
    // Insertion then deletion of the same text cancels out.
    [{ start: 2, end: 2, text: "😀", }, { start: 2, end: 4, text: "", }],
  ]
  for edits in cases {
    let changes = change_set_from_sequential(source.length(), edits[:])
    assert_eq(changes, sequential_reference(source.length(), edits[:]))
    assert_eq(changes.apply(source), apply_sequential(source, edits[:]))
  }
  assert_true(
    change_set_from_sequential(source.length(), cases[4][:]).is_empty(),
  )
  assert_eq(
    change_set_from_sequential(source.length(), []),
    try! @text_change.ChangeSet::empty(source.length()),
  )
}

///|
test "property: sequential change set matches compose reference" {
  let alphabet = ["a", "", "😀", "xy"]
  let seeds : Array[Int32] = @quickcheck.samples(50)
  for raw_seed in seeds {
    let mut state = raw_seed % 1009
    if state < 0 {
      state = -state
    }
    let source = "0123456789"
    let mut length = source.length()
    let edits : Array[@text_change.Edit] = []
    let count = state % 6 + 2
    for _ in 0..<count {
      state = (state * 31 + 7) % 1009
      let start = state % (length + 1)
      state = (state * 31 + 7) % 1009
      let end = start + state % (length - start + 1)
      let text = alphabet[state % alphabet.length()]
      // Keep every boundary on a scalar boundary: only splice at ASCII spots.
      let current = apply_sequential(source, edits[:])
      if (start > 0 && current.code_unit_at(start - 1).is_leading_surrogate()) ||
        (end > 0 && current.code_unit_at(end - 1).is_leading_surrogate()) {
        continue
      }
      if start == end && text == "" {
        continue
      }
      edits.push({ start, end, text, })
      length = length - (end - start) + text.length()
    }
    let changes = change_set_from_sequential(source.length(), edits[:])
    assert_eq(changes, sequential_reference(source.length(), edits[:]))
    assert_eq(changes.apply(source), apply_sequential(source, edits[:]))
  }
}

///|
test "collector cancels adjacent inverse events of the same item" {
  let collector = TextChangeCollector::new()
  // Hide A, then hide and re-show B, then re-show A: everything nests away.
  collector.delete(1, 0, 1)
  collector.delete(2, 0, 2)
  collector.insert(2, 0, "😀")
  collector.insert(1, 0, "A")
  assert_true(collector.events.is_empty())
  // Show then hide the same item also cancels.
  collector.insert(7, 3, "x")
  collector.delete(7, 3, 4)
  assert_true(collector.events.is_empty())
  assert_eq(collector.change_set(5), @text_change.ChangeSet::empty(5))
}

///|
test "collector keeps changes of different items and of separated events" {
  let source = "A😀b"
  let collector = TextChangeCollector::new()
  // A new item replacing an old one with equal text is a real replacement.
  collector.delete(1, 0, 1)
  collector.insert(9, 0, "A")
  // Hiding and re-showing the same item with another change in between does
  // not cancel, but still composes to the exact text.
  collector.delete(2, 1, 3)
  collector.insert(5, 2, "c")
  collector.insert(2, 1, "😀")
  assert_eq(collector.events.length(), 5)
  let changes = collector.change_set(source.length())
  assert_eq(changes.apply(source), "A😀bc")
  // Neither pair cancels: [0, 1) is replaced by a new "A" and [1, 3) by the
  // re-shown emoji, which normalize into one adjacent replacement.
  assert_eq(
    changes,
    @text_change.ChangeSet(source~, edits=[
      { start: 0, end: 3, text: "A😀", },
      { start: 4, end: 4, text: "c", },
    ]),
  )
}
