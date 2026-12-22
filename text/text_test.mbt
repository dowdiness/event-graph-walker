///|
/// Tests for user-friendly text API

///|
/// Test-only Adapter for validating post-commit Internal failure behavior.
struct PartialFailureDoc {
  inner : @text.TextState
  mut delete_calls : Int32
  fail_after : Int32
}

///|
fn PartialFailureDoc::PartialFailureDoc(
  inner : @text.TextState,
  fail_after : Int32,
) -> PartialFailureDoc {
  { inner, delete_calls: 0, fail_after, }
}

///|
pub impl @undo.Undoable for PartialFailureDoc with fn delete_lv(self, lv) -> @undo.CompensatingEditResult raise @undo.UndoError {
  if self.delete_calls >= self.fail_after {
    raise @undo.UndoError::Internal(detail="injected post-commit failure")
  }
  self.delete_calls = self.delete_calls + 1
  @undo.Undoable::delete_lv(self.inner, lv)
}

///|
pub impl @undo.Undoable for PartialFailureDoc with fn undelete_lv(self, lv) -> @undo.CompensatingEditResult raise @undo.UndoError {
  @undo.Undoable::undelete_lv(self.inner, lv)
}

///|
test "TextState Undoable internal errors preserve target detail" {
  let doc = try! @text.TextState::new("alice")
  let result : Result[@undo.CompensatingEditResult, @undo.UndoError] = Ok(
    @undo.Undoable::delete_lv(doc, 99),
  ) catch {
    error => Err(error)
  }
  match result {
    Err(@undo.UndoError::Internal(detail~)) => {
      inspect(detail.contains("target_lv=99"), content="true")
      inspect(detail.contains("missing item id=Lv(99)"), content="true")
    }
    _ => fail("expected detailed internal undo error")
  }

  let undelete_result : Result[@undo.CompensatingEditResult, @undo.UndoError] = Ok(
    @undo.Undoable::undelete_lv(doc, 99),
  ) catch {
    error => Err(error)
  }
  match undelete_result {
    Err(@undo.UndoError::Internal(detail~)) => {
      inspect(detail.contains("target_lv=99"), content="true")
      inspect(detail.contains("missing item id=Lv(99)"), content="true")
    }
    _ => fail("expected detailed internal undo error")
  }
}

///|
test "TextState::new creates empty document" {
  let doc = try! @text.TextState::new("alice")
  inspect(doc.text(), content="")
  inspect(doc.len(), content="0")
  inspect(doc.is_empty(), content="true")
}

///|
test "TextState::insert adds text" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "Hello")
  inspect(doc.text(), content="Hello")
  inspect(doc.len(), content="5")
}

///|
test "TextState::insert at position" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "W")
  let _ = doc.insert(@text.Pos::at(1), "o")
  let _ = doc.insert(@text.Pos::at(2), "r")
  let _ = doc.insert(@text.Pos::at(3), "l")
  let _ = doc.insert(@text.Pos::at(4), "d")
  inspect(doc.text(), content="World")
}

///|
test "TextState::delete removes character" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "Hello")
  let _ = doc.delete(@text.Pos::at(4))
  inspect(doc.text(), content="Hell")
}

///|
test "TextState::delete_range removes text at document start" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "Hello")
  let _ = doc.delete_range(try! @text.Range::from_ints(0, 2))
  inspect(doc.text(), content="llo")
}

///|
test "TextState::delete_range removes text in document middle" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "Hello")
  let _ = doc.delete_range(try! @text.Range::from_ints(1, 4))
  inspect(doc.text(), content="Ho")
}

///|
test "TextState::delete_range removes text at document end" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "Hello")
  let _ = doc.delete_range(try! @text.Range::from_ints(3, 5))
  inspect(doc.text(), content="Hel")
}

///|
test "TextState::replace_range handles shorter replacement" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "abcdef")
  let _ = doc.replace_range(try! @text.Range::from_ints(1, 4), "Z")
  inspect(doc.text(), content="aZef")
}

///|
test "TextState::replace_range rejects malformed text atomically" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "abcdef")
  let before_text = doc.text()
  let before_version = doc.version()
  let malformed = Bytes::from_array([0x00, 0xD8]).to_unchecked_string()
  let result : Result[Unit, @text.TextError] = Ok(
    doc.replace_range(try! @text.Range::from_ints(1, 4), malformed),
  ) catch {
    e => Err(e)
  }
  match result {
    Err(InvalidText(detail~)) => inspect(detail, content="malformed UTF-16")
    _ => fail("Expected InvalidText error")
  }
  inspect(doc.text() == before_text, content="true")
  inspect(doc.version() == before_version, content="true")
}

///|
test "TextState::replace_range handles equal-length replacement" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "abcdef")
  let _ = doc.replace_range(try! @text.Range::from_ints(1, 3), "XY")
  inspect(doc.text(), content="aXYdef")
}

///|
test "TextState::replace_range handles longer replacement" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "abcdef")
  let _ = doc.replace_range(try! @text.Range::from_ints(1, 2), "WXYZ")
  inspect(doc.text(), content="aWXYZcdef")
}

///|
test "TextState::version changes after edit" {
  let doc = try! @text.TextState::new("alice")
  let v1 = doc.version()
  let _ = doc.insert(@text.Pos::at(0), "Hello")
  let v2 = doc.version()
  inspect(v1 == v2, content="false")
}

///|
test "Pos::at clamps negative values" {
  let pos = @text.Pos::at(-5)
  inspect(pos.value(), content="0")
}

///|
test "Range rejects reversed endpoints" {
  let result : Result[@text.Range, @text.TextError] = Ok(
    @text.Range::new(@text.Pos::at(5), @text.Pos::at(3)),
  ) catch {
    error => Err(error)
  }
  match result {
    Err(InvalidRange(start~, end~)) => {
      inspect(start, content="5")
      inspect(end, content="3")
    }
    _ => fail("Expected InvalidRange error")
  }
}

///|
test "Range::from_ints rejects reversed inputs before clamping" {
  let result : Result[@text.Range, @text.TextError] = Ok(
    @text.Range::from_ints(-1, -2),
  ) catch {
    error => Err(error)
  }
  match result {
    Err(InvalidRange(start~, end~)) => {
      inspect(start, content="-1")
      inspect(end, content="-2")
    }
    _ => fail("Expected InvalidRange error")
  }
}

///|
test "TextError::message provides user message" {
  let err : @text.TextError = @text.TextError::InvalidPosition(pos=10, len=5)
  inspect(
    err.message(),
    content="Invalid position: 10 is out of bounds for text of length 5",
  )
}

///|
test "TextError::help provides guidance" {
  let err : @text.TextError = @text.TextError::InvalidPosition(pos=10, len=5)
  inspect(
    err.help(),
    content="Use a position between 0 and 5 (inclusive for insert, exclusive for delete)",
  )
}

///|
test "TextError::InvalidText provides local diagnostics" {
  let err : @text.TextError = @text.TextError::InvalidText(
    detail="malformed UTF-16",
  )
  inspect(err.message(), content="Invalid text: malformed UTF-16")
  inspect(
    err.help(),
    content="Provide valid Unicode text without lone surrogates",
  )
  inspect(
    err.debug(),
    content="TextError::InvalidText { detail: malformed UTF-16 }",
  )
  inspect(err.is_retryable(), content="false")
}

///|
test "TextError::is_retryable for sync errors" {
  let retryable : @text.TextError = @text.TextError::SyncFailed(
    @sync.Failure::MissingDependency(replica_id="peer", sequence=3),
  )
  let not_retryable : @text.TextError = @text.TextError::SyncFailed(
    @sync.Failure::MalformedMessage(detail="test"),
  )
  inspect(retryable.is_retryable(), content="true")
  inspect(not_retryable.is_retryable(), content="false")
}

///|
/// Invalid content surfaces as a shared typed failure, not `Internal`.
/// without parsing diagnostic strings.
test "TextError::SyncFailed(InvalidContent) — message and help" {
  let err : @text.TextError = @text.TextError::SyncFailed(
    @sync.Failure::InvalidContent(detail="insert contains malformed UTF-16"),
  )
  inspect(
    err.message(),
    content="Sync failed: invalid content - insert contains malformed UTF-16",
  )
  inspect(
    err.help(),
    content="Discard this message and consider isolating the peer",
  )
  inspect(err.is_retryable(), content="false")
}

///|
test "TextError::SyncFailed(InvalidContent) — multi-codepoint detail" {
  let multi : @text.TextError = @text.TextError::SyncFailed(
    @sync.Failure::InvalidContent(
      detail="insert must contain exactly one Unicode scalar value",
    ),
  )
  inspect(
    multi.message(),
    content="Sync failed: invalid content - insert must contain exactly one Unicode scalar value",
  )
}

///|
test "SyncSession::export_all and apply" {
  let doc1 = try! @text.TextState::new("alice")
  let doc2 = try! @text.TextState::new("bob")
  let _ = doc1.insert(@text.Pos::at(0), "H")
  let _ = doc1.insert(@text.Pos::at(1), "i")
  let msg = doc1.sync().export_all()
  inspect(msg.is_empty(), content="false")
  inspect(msg.op_count(), content="2")
  let _ = doc2.sync().apply(msg)
  inspect(doc2.text(), content="Hi")
}

///|
test "SyncSession::export_since sends delta" {
  let doc1 = try! @text.TextState::new("alice")
  let doc2 = try! @text.TextState::new("bob")
  let _ = doc1.insert(@text.Pos::at(0), "H")
  let _ = doc1.insert(@text.Pos::at(1), "i")
  let msg1 = doc1.sync().export_all()
  let _ = doc2.sync().apply(msg1)
  let v2 = doc2.version()
  let _ = doc1.insert(@text.Pos::at(2), "!")
  let msg2 = doc1.sync().export_since(v2)
  inspect(msg2.op_count(), content="1")
  let _ = doc2.sync().apply(msg2)
  inspect(doc2.text(), content="Hi!")
}

///|
test "TextState::checkout creates historical view" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "Hello")
  let v1 = doc.version()
  let _ = doc.insert(@text.Pos::at(5), " World")
  let view = doc.checkout(v1)
  inspect(view.text(), content="Hello")
  inspect(doc.text(), content="Hello World")
}

///|
test "Failure::LimitExceeded is not retryable" {
  let err : @text.TextError = @text.TextError::SyncFailed(
    @sync.Failure::LimitExceeded(
      kind=@sync.LimitKind::DecodedOperations,
      limit=10,
      actual=11,
    ),
  )
  inspect(err.is_retryable(), content="false")
  inspect(
    err.message(),
    content="Sync failed: DecodedOperations limit 10 exceeded: got 11",
  )
}

///|
test "Failure::ConflictingIdentity is not retryable" {
  let err : @text.TextError = @text.TextError::SyncFailed(
    @sync.Failure::ConflictingIdentity(replica_id="alice", sequence=0),
  )
  inspect(err.is_retryable(), content="false")
  inspect(err.message(), content="Sync failed: conflicting identity - alice:0")
}

///|
test "Version::empty creates empty version" {
  let v = @text.Version::empty()
  // An empty version equals the initial state of a new document
  let doc = try! @text.TextState::new("test")
  inspect(doc.version() == v, content="true")
}

///|
test "TextState insert at invalid position raises error" {
  let doc = try! @text.TextState::new("alice")
  let result : Result[Unit, @text.TextError] = Ok(
    doc.insert(@text.Pos::at(10), "Hello"),
  ) catch {
    e => Err(e)
  }
  match result {
    Err(InvalidPosition(pos~, len~)) => {
      inspect(pos, content="10")
      inspect(len, content="0")
    }
    _ => fail("Expected InvalidPosition error")
  }
}

///|
test "TextState insert rejects malformed local text atomically" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "seed")
  let before_text = doc.text()
  let before_version = doc.version()
  let malformed = Bytes::from_array([0x00, 0xD8]).to_unchecked_string()
  let result : Result[Unit, @text.TextError] = Ok(
    doc.insert(@text.Pos::at(2), malformed),
  ) catch {
    e => Err(e)
  }
  match result {
    Err(InvalidText(detail~)) => inspect(detail, content="malformed UTF-16")
    _ => fail("Expected InvalidText error")
  }
  inspect(doc.text() == before_text, content="true")
  inspect(doc.version() == before_version, content="true")
}

///|
test "TextState insert validates position before local text" {
  let doc = try! @text.TextState::new("alice")
  let malformed = Bytes::from_array([0x00, 0xD8]).to_unchecked_string()
  let result : Result[Unit, @text.TextError] = Ok(
    doc.insert(@text.Pos::at(1), malformed),
  ) catch {
    e => Err(e)
  }
  match result {
    Err(InvalidPosition(pos~, len~)) => {
      inspect(pos, content="1")
      inspect(len, content="0")
    }
    _ => fail("Expected InvalidPosition error")
  }
}

///|
test "TextState delete at invalid position raises error" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "Hi")
  let result : Result[Unit, @text.TextError] = Ok(doc.delete(@text.Pos::at(5))) catch {
    e => Err(e)
  }
  match result {
    Err(InvalidPosition(pos~, len~)) => {
      inspect(pos, content="5")
      inspect(len, content="2")
    }
    _ => fail("Expected InvalidPosition error")
  }
}

///|
test "TextState::replace_range_and_record undo and redo restore range edit" {
  let doc = try! @text.TextState::new("alice")
  let mgr = @undo.UndoManager::new("alice")
  let _ = doc.insert_and_record(
    @text.Pos::at(0),
    "abcdef",
    mgr,
    timestamp_ms=1000,
  )
  let _ = doc.replace_range_and_record(
    try! @text.Range::from_ints(1, 4),
    "XYZ",
    mgr,
    timestamp_ms=2000,
  )
  inspect(doc.text(), content="aXYZef")
  let _ = mgr.undo(doc)
  inspect(doc.text(), content="abcdef")
  let _ = mgr.redo(doc)
  inspect(doc.text(), content="aXYZef")
}

///|
test "TextState::insert_and_record keeps non-BMP codepoints atomic" {
  let doc = try! @text.TextState::new("alice")
  let mgr = @undo.UndoManager::new("alice")
  let _ = doc.insert_and_record(
    @text.Pos::at(0),
    "a😀b",
    mgr,
    timestamp_ms=1000,
  )
  inspect(doc.text(), content="a😀b")
  inspect(doc.len(), content="3")
  let _ = mgr.undo(doc)
  inspect(doc.text(), content="")
  let _ = mgr.redo(doc)
  inspect(doc.text(), content="a😀b")
}

///|
test "TextState::insert_and_record rejects malformed text atomically" {
  let doc = try! @text.TextState::new("alice")
  let mgr = @undo.UndoManager::new("alice")
  let malformed = Bytes::from_array([0x00, 0xD8]).to_unchecked_string()
  let before_version = doc.version()
  let result : Result[Unit, @text.TextError] = Ok(
    doc.insert_and_record(@text.Pos::at(0), malformed, mgr, timestamp_ms=1000),
  ) catch {
    e => Err(e)
  }
  match result {
    Err(InvalidText(detail~)) => inspect(detail, content="malformed UTF-16")
    _ => fail("Expected InvalidText error")
  }
  inspect(doc.text(), content="")
  inspect(doc.version() == before_version, content="true")
  inspect(mgr.can_undo(), content="false")
}

///|
test "TextState::replace_range_and_record rejects malformed text atomically" {
  let doc = try! @text.TextState::new("alice")
  let mgr = @undo.UndoManager::new("alice")
  let _ = doc.insert_and_record(
    @text.Pos::at(0),
    "abcdef",
    mgr,
    timestamp_ms=1000,
  )
  let before_text = doc.text()
  let before_version = doc.version()
  let malformed = Bytes::from_array([0x00, 0xD8]).to_unchecked_string()
  let result : Result[Unit, @text.TextError] = Ok(
    doc.replace_range_and_record(
      try! @text.Range::from_ints(1, 4),
      malformed,
      mgr,
      timestamp_ms=2000,
    ),
  ) catch {
    e => Err(e)
  }
  match result {
    Err(InvalidText(detail~)) => inspect(detail, content="malformed UTF-16")
    _ => fail("Expected InvalidText error")
  }
  inspect(doc.text() == before_text, content="true")
  inspect(doc.version() == before_version, content="true")
  let _ = mgr.undo(doc)
  inspect(doc.text(), content="")
}

///|
test "TextState unknown undo target preserves causal state" {
  let doc = try! @text.TextState::new("alice")
  let peer = try! @text.TextState::new("bob")
  let mgr = @undo.UndoManager::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "A")
  let _ = doc.delete(@text.Pos::at(0))
  // LV 1 is the local delete operation: it exists in the causal graph but
  // is not a Fugue item and therefore cannot be an undelete target.
  mgr.record_delete(1, "alice", 1000)
  let before_version = doc.version()
  let result : Result[Bool, @undo.UndoError] = Ok(mgr.undo(doc)) catch {
    error => Err(error)
  }
  match result {
    Err(@undo.UndoError::Internal(_)) => ()
    _ => fail("Expected internal undo error")
  }
  inspect(doc.version() == before_version, content="true")
  inspect(mgr.can_undo(), content="false")
  inspect(mgr.can_redo(), content="false")

  let _ = doc.insert(@text.Pos::at(0), "A")
  let _ = peer.sync().apply(doc.sync().export_all())
  inspect(peer.text(), content="A")
  inspect(doc.version() == peer.version(), content="true")
}

///|
test "TextState::replace_range_and_record inserts non-BMP text atomically" {
  let doc = try! @text.TextState::new("alice")
  let mgr = @undo.UndoManager::new("alice")
  let _ = doc.insert_and_record(@text.Pos::at(0), "ab", mgr, timestamp_ms=1000)
  let _ = doc.replace_range_and_record(
    try! @text.Range::from_ints(1, 1),
    "😀X",
    mgr,
    timestamp_ms=2000,
  )
  inspect(doc.text(), content="a😀Xb")
  inspect(doc.len(), content="4")
  let _ = mgr.undo(doc)
  inspect(doc.text(), content="ab")
  let _ = mgr.redo(doc)
  inspect(doc.text(), content="a😀Xb")
}

///|
test "Undo Delete stale visible target preserves sync state" {
  let alice = try! @text.TextState::new("alice")
  let bob = try! @text.TextState::new("bob")
  let alice_mgr = @undo.UndoManager::new("alice")
  let bob_mgr = @undo.UndoManager::new("bob")
  let _ = alice.insert_and_record(
    @text.Pos::at(0),
    "A",
    alice_mgr,
    timestamp_ms=1000,
  )
  let _ = bob.sync().apply(alice.sync().export_all())
  let _ = alice.delete_and_record(
    @text.Pos::at(0),
    alice_mgr,
    timestamp_ms=2000,
  )
  let _ = bob.delete_and_record(@text.Pos::at(0), bob_mgr, timestamp_ms=2000)
  inspect(bob_mgr.undo(bob), content="true")
  let _ = alice.sync().apply(bob.sync().export_all())
  inspect(alice.text(), content="A")
  let before = alice.version()

  inspect(alice_mgr.undo(alice), content="false")
  inspect(alice.sync().export_since(before).is_empty(), content="true")
  inspect(alice_mgr.can_undo(), content="true")
  inspect(alice_mgr.can_redo(), content="false")
}

///|
test "Redo Insert stale visible target preserves sync state" {
  let alice = try! @text.TextState::new("alice")
  let bob = try! @text.TextState::new("bob")
  let alice_mgr = @undo.UndoManager::new("alice")
  let bob_mgr = @undo.UndoManager::new("bob")
  let _ = alice.insert_and_record(
    @text.Pos::at(0),
    "A",
    alice_mgr,
    timestamp_ms=1000,
  )
  let _ = bob.sync().apply(alice.sync().export_all())
  inspect(alice_mgr.undo(alice), content="true")
  let _ = bob.delete_and_record(@text.Pos::at(0), bob_mgr, timestamp_ms=2000)
  inspect(bob_mgr.undo(bob), content="true")
  let _ = alice.sync().apply(bob.sync().export_all())
  inspect(alice.text(), content="A")
  let before = alice.version()

  inspect(alice_mgr.redo(alice), content="false")
  inspect(alice.sync().export_since(before).is_empty(), content="true")
  inspect(alice_mgr.can_redo(), content="false")
}

///|
test "Redo Delete stale absent target preserves sync state" {
  let alice = try! @text.TextState::new("alice")
  let bob = try! @text.TextState::new("bob")
  let alice_mgr = @undo.UndoManager::new("alice")
  let bob_mgr = @undo.UndoManager::new("bob")
  let _ = alice.insert_and_record(
    @text.Pos::at(0),
    "A",
    alice_mgr,
    timestamp_ms=1000,
  )
  let _ = bob.sync().apply(alice.sync().export_all())
  let _ = alice.delete_and_record(
    @text.Pos::at(0),
    alice_mgr,
    timestamp_ms=2000,
  )
  inspect(alice_mgr.undo(alice), content="true")
  let _ = bob.sync().apply(alice.sync().export_all())
  let bob_before_delete = bob.version()
  let _ = bob.delete_and_record(@text.Pos::at(0), bob_mgr, timestamp_ms=3000)
  let _ = alice.sync().apply(bob.sync().export_since(bob_before_delete))
  inspect(alice.text(), content="")
  let before = alice.version()

  inspect(alice_mgr.redo(alice), content="false")
  inspect(alice.sync().export_since(before).is_empty(), content="true")
  inspect(alice_mgr.can_redo(), content="false")
}

///|
test "Undo Insert stale absent target preserves sync state" {
  let alice = try! @text.TextState::new("alice")
  let bob = try! @text.TextState::new("bob")
  let alice_mgr = @undo.UndoManager::new("alice")
  let _ = alice.insert_and_record(
    @text.Pos::at(0),
    "A",
    alice_mgr,
    timestamp_ms=1000,
  )
  let _ = bob.sync().apply(alice.sync().export_all())
  let _ = bob.delete(@text.Pos::at(0))
  let _ = alice.sync().apply(bob.sync().export_all())
  let before = alice.version()

  inspect(alice_mgr.undo(alice), content="false")
  inspect(alice.sync().export_since(before).is_empty(), content="true")
  inspect(alice_mgr.can_undo(), content="false")
  inspect(alice_mgr.can_redo(), content="false")
}

///|
test "post-commit internal failure preserves CRDT prefix and clears history" {
  let source = try! @text.TextState::new("alice")
  let peer = try! @text.TextState::new("bob")
  let manager = @undo.UndoManager::new("alice")
  let _ = source.insert_and_record(
    @text.Pos::at(0),
    "AB",
    manager,
    timestamp_ms=1000,
  )
  let _ = source.insert_and_record(
    @text.Pos::at(2),
    "C",
    manager,
    timestamp_ms=2000,
  )
  inspect(manager.undo(source), content="true")
  inspect(source.text(), content="AB")
  let failing = PartialFailureDoc::PartialFailureDoc(source, 1)
  let result : Result[Bool, @undo.UndoError] = Ok(manager.undo(failing)) catch {
    error => Err(error)
  }
  match result {
    Err(@undo.UndoError::Internal(detail~)) =>
      inspect(detail, content="injected post-commit failure")
    _ => fail("Expected post-commit internal failure")
  }
  inspect(failing.inner.text(), content="A")
  inspect(manager.can_undo(), content="false")
  inspect(manager.can_redo(), content="false")
  inspect(manager.is_tracking(), content="true")

  let _ = peer.sync().apply(failing.inner.sync().export_all())
  inspect(peer.text(), content="A")
  inspect(peer.version() == failing.inner.version(), content="true")
}

///|
test "TextView::runs iterates over runs" {
  let doc = try! @text.TextState::new("alice")
  let _ = doc.insert(@text.Pos::at(0), "Hello")
  let view = doc.checkout(doc.version())
  let runs = view.runs().collect()
  inspect(runs.length(), content="1")
  inspect(runs[0], content="Hello")
}

// =============================================================================
// Gap 3: Network Reconnection/Sync Recovery Tests
// =============================================================================

///|
/// Test: Peer reconnects after divergence - both edited while disconnected
test "sync recovery - peer reconnects after divergence" {
  let doc1 = try! @text.TextState::new("alice")
  let doc2 = try! @text.TextState::new("bob")

  // Initial sync - both start with "Hello"
  let _ = doc1.insert(@text.Pos::at(0), "Hello")
  let msg_init = doc1.sync().export_all()
  let _ = doc2.sync().apply(msg_init)
  inspect(doc1.text(), content="Hello")
  inspect(doc2.text(), content="Hello")

  // Save version before divergence
  let version_before = doc1.version()

  // === Network disconnection - both edit independently ===
  // Alice adds " World"
  let _ = doc1.insert(@text.Pos::at(5), " World")
  inspect(doc1.text(), content="Hello World")

  // Bob adds "!"
  let _ = doc2.insert(@text.Pos::at(5), "!")
  inspect(doc2.text(), content="Hello!")

  // === Reconnection using export_since ===
  // Alice sends her changes since the shared version
  let msg_alice = doc1.sync().export_since(version_before)
  inspect(msg_alice.op_count() > 0, content="true")

  // Bob sends his changes since the shared version
  let msg_bob = doc2.sync().export_since(version_before)
  inspect(msg_bob.op_count() > 0, content="true")

  // Apply changes to each other
  let _ = doc2.sync().apply(msg_alice)
  let _ = doc1.sync().apply(msg_bob)

  // Both should converge to the same text
  inspect(doc1.text() == doc2.text(), content="true")
  // Both insertions should be present
  inspect(doc1.text().contains("World"), content="true")
  inspect(doc1.text().contains("!"), content="true")
}

///|
/// Test: Peer only received partial sync, reconnects with stale version
test "sync recovery - partial operation log" {
  let doc1 = try! @text.TextState::new("alice")
  let doc2 = try! @text.TextState::new("bob")

  // Alice inserts "A" alone so Bob can sync to that specific version
  let _ = doc1.insert(@text.Pos::at(0), "A")

  // Sync only "A" to Bob
  let msg_a = doc1.sync().export_since(@text.Version::empty())
  let _ = doc2.sync().apply(msg_a)
  inspect(doc2.text(), content="A")

  // Alice continues writing, Bob misses it
  let _ = doc1.insert(@text.Pos::at(1), "B")
  let _ = doc1.insert(@text.Pos::at(2), "C")

  // Bob reconnects; Alice sends only the delta
  let bob_version = doc2.version()
  let delta_msg = doc1.sync().export_since(bob_version)
  // Should contain "B" and "C" ops
  inspect(delta_msg.op_count(), content="2")
  let _ = doc2.sync().apply(delta_msg)
  inspect(doc2.text(), content="ABC")
}

///|
/// Test: Use saved old version for export_since, verify correct delta
test "sync recovery - stale version vector" {
  let doc1 = try! @text.TextState::new("alice")
  let doc2 = try! @text.TextState::new("bob")

  // Build up some history
  let _ = doc1.insert(@text.Pos::at(0), "Hello")
  let old_version = doc1.version() // Save this for later
  let _ = doc1.insert(@text.Pos::at(5), " ")
  let _ = doc1.insert(@text.Pos::at(6), "World")
  let _ = doc1.insert(@text.Pos::at(11), "!")

  // Sync everything to doc2
  let full_msg = doc1.sync().export_all()
  let _ = doc2.sync().apply(full_msg)
  inspect(doc2.text(), content="Hello World!")

  // Now test export_since with the old version
  // Should only include ops after "Hello"
  let delta = doc1.sync().export_since(old_version)

  // The delta should have ops for " World!" (7 chars = 7 ops)
  // Each character is a separate op in this implementation
  inspect(delta.op_count(), content="7")
}

///|
/// Test: Two partitions evolve separately, reunify, all three converge
test "sync recovery - network partition reunion (3 peers)" {
  let doc_a = try! @text.TextState::new("alice")
  let doc_b = try! @text.TextState::new("bob")
  let doc_c = try! @text.TextState::new("carol")

  // Initial state: all three have "X"
  let _ = doc_a.insert(@text.Pos::at(0), "X")
  let msg_init = doc_a.sync().export_all()
  let _ = doc_b.sync().apply(msg_init)
  let _ = doc_c.sync().apply(msg_init)
  let shared_version = doc_a.version()

  // === Partition 1: Alice and Bob ===
  // Alice inserts "A"
  let _ = doc_a.insert(@text.Pos::at(1), "A")
  // Sync within partition
  let msg_a = doc_a.sync().export_since(shared_version)
  let _ = doc_b.sync().apply(msg_a)
  // Bob inserts "B"
  let _ = doc_b.insert(@text.Pos::at(2), "B")
  let msg_b = doc_b.sync().export_since(doc_a.version())
  let _ = doc_a.sync().apply(msg_b)

  // Partition 1 now has "XAB"
  inspect(doc_a.text() == doc_b.text(), content="true")

  // === Partition 2: Carol alone ===
  // Carol inserts "C"
  let _ = doc_c.insert(@text.Pos::at(1), "C")
  inspect(doc_c.text(), content="XC")

  // === Reunification ===
  // Exchange all ops
  // Carol sends to Alice
  let carol_ops = doc_c.sync().export_since(shared_version)
  let _ = doc_a.sync().apply(carol_ops)
  let _ = doc_b.sync().apply(carol_ops)

  // Alice sends to Carol
  let alice_ops = doc_a.sync().export_since(shared_version)
  let _ = doc_c.sync().apply(alice_ops)

  // All three should converge
  inspect(doc_a.text() == doc_b.text(), content="true")
  inspect(doc_b.text() == doc_c.text(), content="true")

  // All insertions should be present
  let final_text = doc_a.text()
  inspect(final_text.contains("A"), content="true")
  inspect(final_text.contains("B"), content="true")
  inspect(final_text.contains("C"), content="true")
  inspect(final_text.contains("X"), content="true")
}

///|
/// Test: Both peers have local-only ops, sync both directions simultaneously
test "sync recovery - bidirectional delta after disconnect" {
  let doc1 = try! @text.TextState::new("alice")
  let doc2 = try! @text.TextState::new("bob")

  // Shared initial state
  let _ = doc1.insert(@text.Pos::at(0), "START")
  let msg_init = doc1.sync().export_all()
  let _ = doc2.sync().apply(msg_init)
  let shared = doc1.version()

  // Both make local changes while disconnected
  let _ = doc1.insert(@text.Pos::at(5), "-A1")
  let _ = doc1.insert(@text.Pos::at(8), "-A2")
  let _ = doc2.insert(@text.Pos::at(5), "-B1")
  let _ = doc2.insert(@text.Pos::at(8), "-B2")

  // Compute deltas from shared version (simultaneously)
  let delta1 = doc1.sync().export_since(shared)
  let delta2 = doc2.sync().export_since(shared)

  // Apply deltas (simulate simultaneous network delivery)
  let _ = doc1.sync().apply(delta2)
  let _ = doc2.sync().apply(delta1)

  // Both should converge
  inspect(doc1.text() == doc2.text(), content="true")

  // All local ops from both should be present
  let text = doc1.text()
  inspect(text.contains("A1"), content="true")
  inspect(text.contains("A2"), content="true")
  inspect(text.contains("B1"), content="true")
  inspect(text.contains("B2"), content="true")
}
