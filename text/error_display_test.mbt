///|
/// Hosts that convert an error with `to_string()` keep its payload.
test "text errors display their payload through Error::to_string" {
  let position : Error = @text.TextError::InvalidPosition(pos=7, len=3)
  assert_eq(
    position.to_string(),
    "Invalid position: 7 is out of bounds for text of length 3",
  )
  let internal : Error = @text.TextError::Internal(detail="lost item 12")
  assert_eq(internal.to_string(), "Internal error: lost item 12")
}

///|
test "edit errors display their nested cause" {
  let engine : Error = @text.EditError::Engine(
    @text.TextError::Internal(detail="lost item 12"),
  )
  assert_eq(engine.to_string(), "Internal error: lost item 12")
  let change : Error = @text.EditError::InvalidChange(
    @text_change.ChangeError::OutOfBounds(start=1, end=9, old_length=3),
  )
  assert_eq(
    change.to_string(),
    "Invalid change: range [1, 9) is out of bounds for length 3",
  )
  let undo : Error = @text.EditError::Undo(
    @undo.UndoError::Internal(detail="missing item 4"),
  )
  assert_eq(undo.to_string(), "Internal undo error: missing item 4")
}

///|
test "edit errors display a payload-free condition" {
  let stale : Error = @text.EditError::StaleVersion
  assert_eq(
    stale.to_string(),
    "Stale version: the edit's base is not the current view",
  )
  let unavailable : Error = @text.EditError::Unavailable
  assert_eq(
    unavailable.to_string(),
    "Editor unavailable: reopen the view before editing",
  )
}
