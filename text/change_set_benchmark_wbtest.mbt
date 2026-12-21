///|
/// Isolate the derivation from CRDT setup.
fn bench_change_set(b : @bench.T, payload : Int32, count : Int32) -> Unit {
  let edits : Array[@text_change.Edit] = [
    { start: 0, end: 0, text: "a".repeat(payload), },
  ]
  for i in 0..<count {
    edits.push({ start: payload + i, end: payload + i, text: "x", })
  }
  b.bench(() => b.keep(@document.change_set_from_sequential(0, edits[:])))
}

///|
/// The published change equals the requested multi-range edit, locally and
/// after receipt by a peer.
test "actual edit_many and receive publish the requested change" {
  for count in [1, 4, 1000] {
    for remote in [false, true] {
      let editor = Editor("check-writer")
      guard editor.edit(editor.version(), {
          start: 0,
          end: 0,
          text: "a".repeat(2000),
        })
        is Applied(_) else {
        fail("seed failed")
      }
      let peer = Editor("check-reader")
      guard peer.receive(editor.export_since(Version::empty())) is Applied(_) else {
        fail("seed receive failed")
      }
      let base = editor.version()
      let parts : Array[@text_change.Section] = []
      for _ in 0..<count {
        parts.push(Replace(1, "x"))
        parts.push(Keep(2000 / count - 1))
      }
      let input = @text_change.ChangeSet::from_sections(parts[:])
      guard editor.edit_many(base, input) is Applied(applied) else {
        fail("edit_many failed")
      }
      let update = if remote {
        guard peer.receive(editor.export_since(base)) is Applied(received) else {
          fail("receive failed")
        }
        received
      } else {
        applied
      }
      assert_eq(update.change_set(), input)
    }
  }
}

///|
test "sequential derivation: 1Mi UTF16 units then 1000 inserts" (b : @bench.T) {
  bench_change_set(b, 1048576, 1000)
}

///|
test "sequential derivation: 1000 inserts" (b : @bench.T) {
  bench_change_set(b, 0, 1000)
}

///|
test "sequential derivation: 1000 disjoint descending replacements" (
  b : @bench.T,
) {
  let edits : Array[@text_change.Edit] = []
  for i = 999; i >= 0; i = i - 1 {
    edits.push({ start: i * 2, end: i * 2 + 1, text: "x", })
  }
  b.bench(() => b.keep(@document.change_set_from_sequential(2000, edits[:])))
}
