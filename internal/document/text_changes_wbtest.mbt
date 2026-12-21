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
