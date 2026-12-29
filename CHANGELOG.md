# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- Target MoonBit compiler/core `1.0.0-rc3+59b6157b9` in CI, `.agents/setup`
  and the contributor docs. Types whose fields were all private are now
  declared without `pub`, as rc3 asks. Their fields were never accessible, so
  callers do not change.

## [0.13.1] - 2026-12-22

### Fixed

- `TextError`, `EditError` and `UndoError` implement `Show`. Converting one
  with `Error::to_string()` now yields its message and payload instead of the
  bare constructor path (`…text.EditError.Engine`), so hosts that wrap these
  errors as `Failure` keep the cause. `EditError` displays its nested
  `ChangeError`, `TextError` or `UndoError` message.
- The `LimitExceeded` message reads `limit 10 exceeded: got 11` instead of
  `exceeded by 11`; the value is the observed total, not the overage.

## [0.13.0] - 2026-12-22

### Added

- `Editor::apply_transition(message, limits?)` admits a remote message and
  publishes it in the same step, returning the `TextSyncTransition` so hosts
  can settle admission and publication independently. A visible change or a
  required snapshot closes the open undo group; an empty change keeps it
  joinable; an `Unavailable` publication invalidates the session but still
  returns the transition. It requires an integrated view and refuses one held
  back by `accept_remote`.
- `Editor::export_all`, `Editor::causal_view` and `Editor::clear_undo`, so a
  host can keep one `Editor` as its only document authority.

### Changed

- Target MoonBit compiler/core `1.0.0-rc2+ca74ebe6d` in CI, `.agents/setup`
  and the contributor docs.

### Fixed

- The container document rejection tests assert the raised `DocumentError`
  variant instead of relying on `test "panic ..."`, which MoonBit rc2 no longer
  satisfies with a raised error.

## [0.12.0] - 2026-12-21

### Breaking changes

- Adopt `dowdiness/text_change@0.2.0` and remove the local `text/change_set.mbt`
  implementation. Replace `@text.Utf16Edit` with `@text_change.Edit`,
  `@text.ChangeSet` with `@text_change.ChangeSet`, `@text.ChangeSection` with
  `@text_change.Section`, and `@text.ChangeError` with
  `@text_change.ChangeError`.
- Replace `@text.Editor::new(writer)` with the MoonBit 1.0 custom constructor
  `@text.Editor(writer)`.
- Remove redundant `EditError::ReversedRange` and `EditError::InvalidText`
  variants; range and UTF-16 validation errors are now unified under
  `EditError::InvalidChange(@text_change.ChangeError)` (`OutOfBounds` and
  `InvalidText`).
- `TextPublication::Exact` now carries one `@text_change.ChangeSet` instead of
  `Array[TextEffect]`, and `TextEffect` is removed. The change is in UTF-16
  code units against the visible text at `version_before()`, with all edits in
  that one base coordinate space, so it can be passed directly to
  `ChangeSet`-based consumers such as an incremental parser. Duplicate,
  pending-only, and losing deliveries, and edits cancelled within the same
  delivery, publish an empty change
  whose `old_length` is the current UTF-16 length. Replace effect replay with
  `changes.apply(text_before)`, and scalar `Pos`/`Range` handling with UTF-16
  offsets. `SnapshotRequired` and `Unavailable(error)` are unchanged.
- `TextUpdate` now records only its `change_set()`. The sequential
  `TextUpdate::edits()` and the redundant `before_len` field are removed; use
  `change_set()` and `change_set().old_length`. A hide and re-show of the same
  item cancels when nothing changes in between, while replacing text with equal
  text inserts new items and is published as a replacement. A receive whose
  change is empty no longer ends `JoinPrevious` eligibility.

### Changed

- Target MoonBit compiler/core `1.0.0-rc1+3c0520448` in CI and migrate
  deprecated iterator and set APIs without changing text schema 2.

### Fixed

- `UndoManager.undo()` and `redo()` now close time-based capture, so an edit
  made within `capture_timeout_ms` after an undo no longer joins the older
  undo group below it.

## [0.11.0] - 2026-11-23

### Breaking changes

- `TextState.text()`, `len()`, and `is_empty()` now raise `TextError` when the
  projection is unavailable. Ordinary reads and mutations do not implicitly
  rebuild a failed projection.
- `TextSyncTransition.effect_availability()` is replaced by `publication()`,
  returning `TextPublication::Exact(effects)`, `SnapshotRequired`, or
  `Unavailable(error)`. `admission_result()` exposes acceptance independently
  of publication; `report()` raises an unavailable projection's error first.
  Admission failure does not imply rollback of committed operations.
- `history.CausalSnapshot` and `causal_snapshot()` become `CausalView` and
  `causal_view()`. The view is live, not a frozen graph. Replace per-LV
  `children_count(lv)` calls with one owning `children_counts()` array per
  diagnostic refresh. Custom view constructors now supply that bulk callback.
- See [the v0.11 migration guide](docs/migration/to-v0.11.md)
  for coordinate contracts and Undo ownership. Text schema 2 is unchanged.

### Added

- `text.Editor` provides version-checked UTF-16 edits, atomic multi-range
  requests, receive, and selective Undo/Redo with exact `TextUpdate` results.
  Outcomes distinguish `Applied`, unchanged `Rejected`, and
  `Invalidated` sessions whose history may have advanced. Invalidated sessions
  require explicit reopening; the Editor instance itself can be reused.
- One history and one editing projection support history-only `accept_remote()`
  without changing the displayed text, expected edit version, or Undo history.
  `version()` identifies the displayed cut; `history_version()` identifies
  accepted history, excluding operations still waiting for dependencies.
- `advance_view()` explicitly projects accepted history while preserving EGW
  selective Undo. `reopen_view()` rebuilds the complete accepted cut and clears
  Undo, including after projection failure. Hosts must establish a new native
  input/Undo baseline when publishing that snapshot. History admission and export
  remain available after session invalidation. `receive()` both admits and
  advances, and invalidates the session on failure even if its version is unchanged.
- Normalized UTF-16 `ChangeSet` values and composition. Updates expose sequential
  edits or a lazily derived base-coordinate change set, without a snapshot diff.
- Explicit caller-defined Undo groups, plus Editor policies `NewGroup`,
  `JoinPrevious`, and `NoHistory` for applications that own their Undo behavior.

### Performance

- Projection batches collect/coalesce exact UTF-16 changes while batching
  locator splices and deletions. Qualifying descending edits derive a change
  set directly instead of repeatedly composing intermediate sets.
- Causal storage and traversal use intervals rather than per-event graph nodes;
  warm graph-version membership uses per-agent interval indexes while exported
  versions remain owning snapshots.
- Pending-origin validation looks up operation kind without decompressing
  stored payloads.

### Scope

- The experimental run-wire decoder and Loomark investigation tools are not
  included. Existing experimental archive/restore APIs retain their experimental
  status. Loom parser changes and Canopy/Loomark integration ship separately.
- History-only admission is in-memory, not a durable receipt acknowledgement.
  No new persistence codec, crash-recovery protocol, or preservation of native
  Undo across reopening is promised by this release.

## [0.10.0] - 2026-11-18

### Breaking changes

- Requires MoonBit 0.10.21; CI pins compiler and core to
  `0.10.21+06da1ed44`. Older compilers are no longer supported. See
  [the v0.10 migration guide](docs/migration/to-v0.10.md).
- Resolves `dowdiness/rle@0.4.0`, `dowdiness/btree@0.3.0` and
  `dowdiness/order-tree@0.3.0`. Applications that also depend on these modules
  must adopt their typed-error APIs (`raise RleError` instead of `Result`).

### Changed

- Use `moonbitlang/quickcheck@0.15.1` and `moonbitlang/x@0.5.7`;
  `dowdiness/alga@0.5.0` is unchanged.
- Adopt rle 0.4.0 typed errors without `try!` in library code: an
  operation-run append failure now raises an internal `OpLogError` instead of
  being ignored, and `VisibleRun` slicing raises `RleError`.
- Apply the MoonBit 0.10.21 formatter, including `#derive(...)` attributes and
  `Int32` spelling in generated interfaces. Public facade signatures are
  unchanged.

## [0.9.0] - 2026-11-18

### Breaking changes

- `TextAdmissionTransition` is renamed to `TextSyncTransition`; its `finish()`
  and `availability()` methods become `report()` and `effect_availability()`.
- Requires MoonBit 0.10.15; CI pins compiler and core to
  `0.10.15+943464bfa`. Older compilers are no longer supported.
- Internal `VersionVector`'s `Shrink` implementation now uses
  `moonbitlang/core/quickcheck/shrink`, not the external QuickCheck trait.
  See [the v0.9 migration guide](docs/migration/to-v0.9.md).

### Added

- Experimental `TextState::export_compact_experimental` and
  `TextState::restore_compact_direct_experimental` for compact history
  archives and validated direct restore.

### Changed

- Use published `dowdiness/alga@0.5.0`, `dowdiness/rle@0.3.0`,
  `moonbitlang/quickcheck@0.15.0`, and `moonbitlang/x@0.5.5`.
- Preserve incremental text projection and avoid full-history scans during
  sparse-version delta export.

### Fixed

- Explicitly qualify the container synchronization RLE iterator call so its
  package import is recognized by MoonBit.

## [0.8.0] - 2026-08-28

### Breaking changes

- Text synchronization now uses schema 2 for both `SyncMessage` and `Version`.
  Schema 1 text payloads are rejected. Text operation identity follows exact
  EG-walker semantics: `(agent, sequence)` is stable identity, declared parents
  define causality, and versions carry an exact frontier plus sparse per-agent
  sequence ranges.
- Version encoding and decoding are bounded at 512 KiB, 4,096 frontier entries,
  4,096 agent entries, and 4,096 total ranges. Encoding raises `TextError`
  rather than emitting a Version the decoder would reject.
- Canonical text SyncMessage bytes use the v2 domain. Tree and container schemas
  are unchanged. See
  [`docs/migration/text-schema-2.md`](docs/migration/text-schema-2.md).

## [0.7.1] - 2026-08-02

### Changed

- Updated `dowdiness/btree` from 0.1.0 to 0.2.0 and `dowdiness/order-tree`
  from 0.1.1 to 0.1.2.

## [0.7.0] - 2026-08-02

### Added

- `UndoManager::stop_capturing` forces the next recorded local edit to start a
  new undo group without clearing history or disabling tracking.
- `Document::properties` and `TreeState::properties` return owning snapshots of
  current winning property key/value pairs sorted by MoonBit's deterministic
  shortlex `String` comparison. Missing nodes return empty snapshots, while
  nodes retained under the trash sentinel keep their current properties.

## [0.6.0] - 2026-07-28

### Breaking changes

- The public `undo.Undoable` interface now hides visibility lookup and returns
  `CompensatingEditResult::Applied` or `::Stale` from `delete_lv` and
  `undelete_lv`. Custom adapters must follow the migration guide in
  [`docs/migration/undo-api.md`](docs/migration/undo-api.md).
- The legacy `UndoError::ItemNotFound` variant has been removed. Stale targets
  are reported as `CompensatingEditResult::Stale` instead.
- `TextError` now includes `InvalidText(detail)` for malformed local UTF-16.
  Exhaustive error matches must handle the new variant.

### Changed

- `UndoManager::undo` and `redo` return `false` when the selected group is
  entirely stale. Stale groups emit no CRDT operation or synchronization delta.

### Fixed

- Remote admission now preflights dependency-ready operations, including
  pending dependents and Fugue origins, before mutating shared state.
- Direct `OpLog`, `Document`, and `Branch` admission now rejects a reused
  `RawVersion` with different logical parents, content, or origins. Destination-
  local LVs and parent order remain non-conflicting, matching the public
  synchronization façades.

### Performance

- Remote operation admission now uses incremental dependency planning instead
  of repeated fixed-point scans while preserving pending-first compatibility
  order. For reverse chains of 10,000 operations, release-mode planner
  preparation medians improved by 318.6x on wasm-gc and 270.6x on JS against
  the test-only fixed-point oracle. The integrated Document path improved by
  105.3x and 90.4x, respectively, against immediate pre-cutover runs.
- Rebuilding stale-dominated ready snapshots reduced the affected single-
  delivery lifecycle median from 12.00 ms to 3.57 ms on wasm-gc and from
  12.72 ms to 5.25 ms on JS, improvements of 70.25% and 58.73%. Clean and
  batched control paths retain their existing behavior.

## [0.5.0] - 2026-07-23

### Breaking changes

- `text.Range` is now opaque. Constructors `Range::new` and
  `Range::from_ints` raise `TextError::InvalidRange` when `start` > `end`.
  Endpoints are exposed via `start()` and `end()` methods, while `TextState`
  mutation methods continue to validate document-length bounds.

### Added

- Added `peer_sync`, `peer_sync/text`, and `peer_sync/container` as a shared,
  peer-free synchronization policy companion. The opaque policy state emits
  transport-neutral decisions for bootstrap, incremental exchange, recovery,
  and terminal escalation. Peer identity, retry budgets, scheduling, payload
  routing, and application projection remain caller-owned; EGW façades remain
  the sole owners of causal pending operations.

### Changed

- Structural sync decode now separates receiver-independent shape validation
  from receiver limit and policy checks. Encoded-size, operation-count,
  parent-count, and pending-count limits are enforced atomically during
  preparation. Wire shape and `Apply`/`Defer` outcomes are unchanged.
- `internal/core` `Frontier` is now invariant-preserving and opaque. Both
  `from_array` and `FromJson` canonicalize duplicates in first-occurrence
  order; callers use `iter`, `length`, or the defensive `to_array`.
- `RawVersion` and `OpRun` JSON decoding now validates non-empty agent
  identities and non-negative sequences, with sequence-range overflow
  protection. `OpRun` decoding uses field-specific paths and identity checks.
- Removed the unused `Op::FromJson` implementation from `internal/core`.
  `Op::ToJson`, trusted constructors, and existing JSON wire shapes remain
  available; generic `Op` decoding is intentionally not replaced.

### Fixed

- Container text emission no longer creates an invalid `RawVersion("", 0)`
  placeholder identity. `Document::emit_text_op` returns the stable identity
  after applying and recording the operation, and `Document::insert_text`
  consumes that result directly when recording undo state.

### Performance

- Monotonic tree-operation histories now append with constant ordering-
  comparison work, while genuinely out-of-order insertions use binary search
  to locate their replay point. A local release-mode wasm-gc comparison reduced
  the 10,000-operation reverse causal batch from 824.35 ms to 419.74 ms.
- Added release-mode container baselines and deterministic comparison-count
  coverage for ordering-complexity regressions.
- Added JS and wasm-gc decision benchmarks for sequential insertion, concurrent
  midpoint insertion, ancestry queries, and mixed edit/query workloads, plus
  property coverage for Fugue ancestry invariants.

See [Migrating to v0.5](docs/migration/to-v0.5.md).

## [0.4.0] - 2026-07-20

### Breaking changes

- Synchronization identities are stable `(replica_id, sequence)` pairs.
  Replica-local logical versions are no longer part of public APIs or wire
  payloads. v0.3 arrays and mixed v0.3/v0.4 synchronization are unsupported.
- `text`, `tree`, and `container` now expose their own opaque `Version`,
  `SyncMessage`, `SyncSession`, and `SyncReport` types through the common
  `state.sync().export_all()`, `export_since(version)`, and `apply(message)`
  shape. Raw operation export/apply APIs and public versioned-operation
  records were removed.
- `TreeNodeId` is owned by the `tree` and `container` façades. Generated
  public interfaces no longer import any `internal/` package.
- JSON uses strict schema-1, façade-specific envelopes. Unknown fields,
  legacy arrays, negative identifiers, duplicate entries, dependency cycles,
  identity forks, and invalid content are rejected.
- Replica IDs must be non-empty and globally unique per replica instance.
  Reuse is detected during synchronization as a conflicting identity.

### Added

- Public `sync` package with opaque, custom-constructed `Limits` and shared
  `Failure` classifications. Defaults are 16 MiB encoded input, 100,000
  decoded operations, 10,000 pending operations, and 256 parents per
  operation.
- Domain-separated deterministic canonical bytes for text, tree, and
  container sync messages.
- Live `Document::causal_snapshot()` support for container tree and block-text
  histories.
- Generated 2–5 replica container convergence coverage and strict protocol
  regression tests.

### Fixed

- Remote ingestion now completes validation, conflict detection, dependency
  ordering, and resource preflight before mutating graph, tree, text, caches,
  or pending state. Exact duplicates are idempotent; conflicting identities
  are failure-atomic.
- Container block-text insert IDs, origins, delete targets, and undo targets
  use stable operation identities and translate to receiver-local storage only
  inside the façade shell.
- Empty local text inserts are true no-ops and empty remote insert records are
  rejected.
- Undo/redo preflights stale commands and preserves both the failing source
  suffix and already-applied inverse commands after unexpected failures.
- `CausalSnapshot` no longer exposes `CausalGraph`, `GraphEntry`, or a public
  `from_graph` constructor.

See [Migrating to v0.4](docs/migration/to-v0.4.md).

## [0.3.0] - 2026-05-07

### Added

- New public package `dowdiness/event-graph-walker/history` exposing a
  read-only `CausalSnapshot` view over a document's causal DAG. The snapshot
  type is intentionally narrow — it provides `op_count`, `frontier`, `entry`,
  and `children_count` accessors plus an opaque `SnapshotEntry` with
  `parents`, `agent`, `seq` accessors. The internal `CausalGraph` storage
  layout, its `@alga.DirectedGraph` impl, and `GraphEntry` field shape are
  unreachable from downstream consumers — the only construction primitive
  (`CausalSnapshot::from_graph`) takes `@causal_graph.CausalGraph` from the
  internal `causal_graph` package, which downstream cannot import.
- `Document::causal_snapshot()` and `TextState::causal_snapshot()` accessors
  that return a `CausalSnapshot` aliased to the live document. Snapshots are
  cheap to construct but reflect future mutations of the document; callers
  that need a frozen view should copy what they need.
- `CausalGraph::op_count()` and `CausalGraph::children_count(lv)` public
  accessors (used by the new `history` package; safe for direct use within
  the module).

### Notes

- This is an additive release. Existing consumers do not need to change.

## [0.2.0] - 2026-05-06

First tracked release after 0.1.0 shipped to mooncakes. 0.1.0 exposed the
eg-walker internals (`causal_graph`, `document`, `oplog`, `branch`, `fugue`,
`rle`) as public top-level packages. This release moves all of them behind
`internal/` and introduces stable public facades for text, tree, undo, and
container document APIs. **Upgrades from 0.1.0 are not source-compatible** —
see BREAKING CHANGES below.

### ⚠ BREAKING CHANGES

- **Internal packages sealed.** The following packages moved under `internal/`
  and are no longer importable from outside this module: `causal_graph`,
  `core`, `document`, `oplog`, `branch`, `fugue`, `fractional_index`,
  `movable_tree`. Consumers must switch to the public facades (`text`,
  `tree`, `undo`, `container`). Note: a handful of internal type names
  (`@movable_tree.TreeNodeId`, `@movable_tree.TreeOp`,
  `@causal_graph.VersionVector`, `@core.RawVersion`) still appear in facade
  signatures as opaque values — consumers receive and pass them but cannot
  import the defining packages.
- **`rle` package removed** from the public API. It shipped in 0.1.0 but was
  never an intended public surface.
- **`TextDoc` renamed to `TextState`** for consistency with the new
  `TreeState` and `UndoManager` facades. (`23864e8`)
- **`TextState::insert` and `TextState::delete` now return `Unit`** instead
  of `Change`. The `Change` intermediate type has been removed from the
  public API; sync is driven through `TextState::sync()` / `SyncMessage`
  rather than exposed `Change` values.
- **`SyncFailure` enum gained `Timeout(detail~)` and `Cancelled(detail~)`
  variants.** Consumers with exhaustive matches must add arms for these.
- **Public types and methods removed from `text`:** `Change`, `TextSpan`,
  `TextDoc::from_document`, `TextDoc::inner_document`,
  `TextView::from_branch`, `TextView::inner_branch`, `TextView::to_rle`,
  `TextView::to_spans`, `SyncMessage::new`, `SyncMessage::get_heads`,
  `SyncMessage::get_ops`, `SyncSession::new`,
  `TextError::from_branch_error`, `TextError::from_document_error`,
  `TextError::from_oplog_error`, `Version::from_frontier`,
  `Version::to_frontier`, plus the `Show` impls for `Pos`, `Range`, and
  `SyncMessage`. These leaked internal representations. Sync wire-format
  helpers (`SyncMessage::to_json_string` / `from_json_string`,
  `Version::to_json_string` / `from_json_string`) cover the JSON
  serialization path; the removed inspection / construction helpers
  (`Change`, `TextSpan`, `to_rle`, `to_spans`, `get_heads`, `get_ops`,
  `SyncMessage::new`, `SyncSession::new`, `Version::from_frontier`,
  `Version::to_frontier`) have no like-for-like replacements — if you
  depended on them, file an issue.

  (`Document::apply_remote_sync_message` returning `SyncReport` instead of
  `Unit` is documented under Added below — `Document` is new in 0.2.0 and
  has no 0.1.0 predecessor, so it's not a 0.1.0→0.2.0 break.)
- **Inserts at position 0 on non-empty text now land at the beginning of the
  document** rather than the end. The prior `find_parent_and_side` rule
  diverged from Algorithm 1 of the Fugue paper; see ADR
  `docs/decisions/2026-03-31-fugue-find-parent-and-side-fix.md`. Saved
  documents created with the old rule will not round-trip identically.
  (`ab9cfbc`)

### Added

- **New `tree/` public facade** — MovableTree CRDT (Kleppmann's undo-do-redo
  algorithm + fractional indexing) exposed through `TreeState`. The CRDT
  shipped as `TreeDoc` in `1a25cfb` and was renamed to `TreeState` in
  `2b69807` for consistency with `TextState`.
- **New `undo/` public facade** — `UndoManager` plus `Undoable` trait. Text
  integration is via `TextState::insert_and_record`,
  `TextState::delete_and_record`, `TextState::replace_range_and_record`,
  `TextState::delete_range_and_record`.
- **New `container/` public facade** — top-level `Document` struct. Initial
  commit (`6d17462`) shipped the tree-backed `Document`; block-text ops
  (`a062000`), sync substrate (`68bda63`), and document-level undo grouping
  (`3e9cdf2`) landed in follow-up commits.
- **Document-level undo grouping** — multiple ops within a single document
  transaction are grouped as a single undoable unit. (`3e9cdf2`)
- **Positional move operations** — `Document::move_node_before` and
  `Document::move_node_after` reposition tree nodes relative to siblings.
  (`9d175ed`)
- **`SyncReport` from remote sync** — `Document::apply_remote_sync_message`
  returns a `SyncReport` with sync-layer counters (`applied_tree_ops`,
  `applied_text_ops`, `duplicate_ops`, `pending_ops`). Counters reflect
  version-record dedup, not payload-layer state changes; see the
  `SyncReport` doc comment in `container/document.mbt` for the full
  semantics, including caveats about mixing direct `apply_remote_op` with
  sync-message ingestion. (`051524c`)
- **Container sync substrate** — bidirectional sync between container peers
  over a message-passing channel. (`68bda63`)
- **Document text operations** — `insert_text`, `delete_text`, `replace_text`,
  `get_text`, `text_len` on `Document`. (`a062000`)
- **`TextBlock` with per-block `FugueTree`** — multi-block documents have
  one Fugue text CRDT per block, with all blocks sharing the document's
  global logical-version (LV) space so cross-block ordering remains
  causally consistent. (`a06bd6a`)
- **`create_node_after`** — positional sibling insertion in the tree. (`5bed0cf`)
- **Public `TreeNodeId` surface** — public constructor and field accessors;
  `tree_node_id_key`, `tree_node_id_eq` for external consumers; `TreeNodeId`
  re-exported from the tree and container facades. (`d2d8944`, `1754355`,
  `a0c34e5`)
- **Text range operations** — `TextState::delete_range` and
  `TextState::replace_range` on the public text API.
- **Sync message and version JSON serialization** —
  `SyncMessage::to_json_string` / `from_json_string` and
  `Version::to_json_string` / `from_json_string`.

### Changed

- **CausalGraph internals rewritten** for better cache locality (flat arrays
  + children index, on top of the `alga` graph dep). No public API change;
  improves walker / merge throughput on large oplogs. (`bfe915f`, `e010461`)
- **`export_sync_message` raises instead of aborting** — now raises
  `DocumentError` on failure so callers can recover. (`eace9bb`)
- **MoonBit v0.9 syntax migration** — `derive(Show)` → `derive(Debug)` plus
  manual `Show` impls where used by `inspect`; `substring()` → slice syntax;
  `not()` → `!()`. Consumers building this package need MoonBit ≥ v0.9.
  (`21529fb`, `2fe392b`, `223cc78`, `8461520`)

### Fixed

- **Fugue `find_parent_and_side`** aligned with Algorithm 1 of the Fugue
  paper (see ADR `docs/decisions/2026-03-31-fugue-find-parent-and-side-fix.md`),
  correcting parent-side assignment during concurrent inserts. (`ab9cfbc`)
- **Position cache** guards against `FugueMax` position rewriting, preventing
  stale cache entries after tombstone promotion. (`187faa2`)
- **`create_node_after`** correctly handles equal-positions and missing-after
  edge cases. (`0baae40`)
- **Tree ops raise `TreeError`** instead of `abort`, avoiding unrecoverable
  crashes on invalid input. (`74dc069`; error type later renamed in `2b69807`)

### Performance

- **Incremental position cache** for non-sequential inserts cuts worst-case
  cost on random-order workloads; snapshot in `docs/benchmarks/`.
  (`976c652`, `f76ec06`)
- **Incremental cache update on `apply_remote`** avoids a full cache rebuild
  per incoming operation. (`c3bfbb4`)

## [0.1.0]

Initial release published to mooncakes:
<https://mooncakes.io/docs/dowdiness/event-graph-walker@0.1.0>. No prior
changelog was maintained. Public surface was a flat set of packages (`text`,
`causal_graph`, `document`, `oplog`, `branch`, `fugue`, `rle`); `rle` is
removed entirely, the rest are sealed under `internal/` and superseded by
the new public facades described above.

[Unreleased]: https://github.com/dowdiness/event-graph-walker/compare/v0.11.0...HEAD
[0.11.0]: https://github.com/dowdiness/event-graph-walker/compare/v0.10.0...v0.11.0
[0.10.0]: https://github.com/dowdiness/event-graph-walker/compare/v0.9.0...v0.10.0
[0.9.0]: https://github.com/dowdiness/event-graph-walker/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/dowdiness/event-graph-walker/compare/v0.7.1...v0.8.0
[0.7.1]: https://github.com/dowdiness/event-graph-walker/compare/v0.7.0...v0.7.1
[0.7.0]: https://github.com/dowdiness/event-graph-walker/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/dowdiness/event-graph-walker/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/dowdiness/event-graph-walker/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/dowdiness/event-graph-walker/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/dowdiness/event-graph-walker/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/dowdiness/event-graph-walker/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/dowdiness/event-graph-walker/releases/tag/v0.1.0
