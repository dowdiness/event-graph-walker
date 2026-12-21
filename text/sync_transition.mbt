///|
/// Exact carries the visible change in UTF-16 code units against the text at
/// `version_before`, ready for `ChangeSet`-based consumers; it is empty when
/// nothing visible changed. SnapshotRequired means the projection is valid but
/// the caller must re-read the full text. Unavailable means the projection
/// must be reopened before it can be read again.
pub(all) enum TextPublication {
  Exact(@text_change.ChangeSet)
  SnapshotRequired
  Unavailable(TextError)
}

///|
pub struct TextSyncTransition {
  priv version_before : Version
  priv version_after : Version
  priv publication : TextPublication
  priv result : Result[SyncReport, TextError]
}

///|
fn TextSyncTransition::TextSyncTransition(
  version_before : Version,
  version_after : Version,
  publication : TextPublication,
  result : Result[SyncReport, TextError],
) -> TextSyncTransition {
  { version_before, version_after, publication, result, }
}

///|
pub fn TextSyncTransition::version_before(self : TextSyncTransition) -> Version {
  self.version_before
}

///|
pub fn TextSyncTransition::version_after(self : TextSyncTransition) -> Version {
  self.version_after
}

///|
pub fn TextSyncTransition::publication(
  self : TextSyncTransition,
) -> TextPublication {
  self.publication
}

///|
/// Admission is independent of whether the editing projection can be published.
/// Return data so callers can inspect admission and publication independently.
#warnings("-result_error_return")
pub fn TextSyncTransition::admission_result(
  self : TextSyncTransition,
) -> Result[SyncReport, TextError] {
  self.result
}

///|
/// Failure can follow committed changes; reconcile effects before propagating it.
pub fn TextSyncTransition::report(
  self : TextSyncTransition,
) -> SyncReport raise TextError {
  if self.publication is Unavailable(error) {
    raise error
  }
  match self.result {
    Ok(report) => report
    Err(error) => raise error
  }
}
