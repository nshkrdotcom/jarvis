# Jarvis agent instructions

## Greenfield development

Until the owner declares a stable data baseline, use fresh development profiles
when formats or enrollment change. Earlier compatibility and migration instructions
below do not apply to these profiles. Do not add legacy readers, migrations or
dual write paths. Treat recorder trial data as disposable. Keep current-format
restart, replay, authorization and recovery checks intact. Never delete source
workspaces, signing credentials or unrelated user data during profile cleanup.

Run the engineering checks below only for changes to code, tests, dependencies,
build or runtime configuration, or release scripts. For documentation alone,
check the diff, links and formatting.

- For those engineering changes, run the root aliases `mix format` (Blitz
  force format) and `mix quality --release` before committing. Preserve the
  locked dependencies and workspace configuration. Use existing build commands.
- Maintain the core/host boundary. The trusted in-VM checkout source admits
  scoped evidence; the Menu Nook host owns Git reads, grants and user-facing
  presentation. Models only interpret authorized bounded local evidence.
- Preserve durable ledger migration, exact observation contracts, owner and
  generation fences, atomic admission, forgetting and cancellation. Do not
  replace tests with weaker assertions to get a green gate.
- Actual local model behavior, native Windows acquisition and installed
  operation are qualified by the sibling Menu Nook product script. Keep
  source review, actual execution, and user-facing usefulness distinct.

## Development observability (Jarvis + Menu Nook)

The installed provider owns `Jarvis.Diagnostics` under its existing Jarvis host
supervisor. Standalone Jarvis can opt in by supervising `Jarvis.Diagnostics`;
without it tracing is a no-op. No extra package, service, cloud route or native
stream is required. Trace is operational evidence, never permission or proof of
semantic correctness. Do not add arbitrary `inspect`/Logger dumps to diagnose
failures. Use the existing trace schema and add explicit safe fields if needed.

- **First response to any qualification or live failure:** read the returned
  `JARVIS_TRACE_BEGIN`/`END` records. Identify boot ID, sequence range, UTC time,
  monotonic duration, BEAM PID, component, operation, stage, status and reason.
  Correlate checkout work by project + trace, and admission by project +
  generation + sequence. Correlate interpretation by context/anchor + trace;
  distinguish queued, started, provider, decode, reconcile, worker return and
  durable settlement. `retained: true` means the durable transition succeeded;
  an accepted model response alone is not a durable result. SQLite revision
  and stage identify the last write/CAS. Exception class and up to four code
  frames (module/function/arity/line, no arguments) identify code failures.
- **History diagnosis:** find `checkout_started` for the opaque project ID on
  the product card, then `history_tip` (observed HEAD), `git_command` (operation,
  exit code, output byte count, duration), `history_chain` (frontier, first
  commit/parent, last commit, exact check), `history_page` (offset, examined,
  included, withheld and remaining) and `checkout_admission`. A first-parent
  mismatch is not proof of an amend: compare the recorded identities. A tip
  mismatch may be a concurrent HEAD change. A revision-list error is distinct
  from a chain error; do not infer it is a rewrite. Reconciliation is a
  separate candidate/blocked/retained transition. Confirm the actual current
  chain in the checkout with read-only Git only if the metadata is insufficient.
  Never reset the frontier or silently re-enroll, delete or expand grants.
- **BEAM health:** snapshot includes scheduler/process/port/run-queue/memory
  counters and selected registered-process alive/status/mailbox length/memory/
  reductions/PID. Compare two snapshots to distinguish inactivity from work in
  progress. `boot_id` changes when the trace owner restarts. The 1,024-event
  in-memory ring is bounded: `overwritten`, `omitted_by_limit`, `snapshot_gaps`
  and `last_seq` indicate lost/in-flight events. Do not interpret a missing
  event as proof an action did not happen. Critical store/start/worker exception
  breadcrumbs also use the existing provider logs with `jarvis_trace` prefix.
  A fatal VM exit before emission cannot be reconstructed from this ring.
- **Privacy and safety:** all fields are allowlisted and bounded in
  `Jarvis.Diagnostics`. IDs are opaque revision/project/context IDs or hashes;
  codes are controlled atoms, counts and booleans. No raw Git output, paths,
  source text, captured input, prompt/completion, tokens, SQL, exception
  message, process state/dictionary/messages, profile database or backup.
  Keep ordinary product summaries and trace separate. Never print/upload raw
  provider logs or private profile files. Do not use `:sys.get_state`, process
  message tracing, broad Logger inspection or arbitrary VM process dumps as
  substitutes. Do not add user-controlled atoms or place arbitrary strings in
  identifier fields. Use `Trace.exception` for class/code location and
  `Trace.outcome` for safe result categories. No credential collection.
- **Adding instrumentation:** extend event/field allowlists and privacy tests
  deliberately; pass correlation with `with_context` across spawned tasks.
  Use monotonic elapsed time; emit at boundaries and failures, not per byte,
  capture event or polling iteration. Keep the optional trace nonblocking,
  bounded, failure-isolated, and never let it influence authorization,
  persistence or the task's return value. Assert admission/settlement, retry,
  restart, bounded retention and absence of private markers in tests.

Menu Nook's `scripts/qualify-jarvis-product.ps1 -Install` automatically reports
safe trace metadata for the disposable fixture failures and the installed
startup/report. It saves the installed snapshot as `out/jarvis-trace-last.json`
and prints a bounded selection. Return the trace and the gate output, not the
private backup. For a currently running installed provider, an optional
read-only inspection is (PowerShell 5.1):

```powershell
$t = Invoke-RestMethod 'http://127.0.0.1:47291/jarvis?trace=1'
$t | ConvertTo-Json -Depth 12
```

For a focused last-event view, keep the header for boot/loss accounting and use
`$t.events | Select-Object -Last 30 | ConvertTo-Json -Depth 12`. The endpoint
is GET-only, IPv4 loopback with exact Host/port and same-origin checks, does not
create a session or call the runtime, and responds `no-store`. It is a local
development metadata surface, not an authentication boundary against other
local processes. Never bind it to a non-loopback interface. The operator does
not need to open the UI, attach a remote BEAM shell or hand-create a fixture.


## Checkout convergence and retained coverage (D018)

`checkout_position/2` now includes a query-only `coverage` projection for the
in-progress commit or completed frontier, computed from retained evidence, not
the limited presentation window. `path_coverage_complete` requires a contiguous
retained prefix from offset zero through the declared path count. Legacy partial
sampling is explicitly unknown. `included_in_prefix` and `withheld_in_prefix`
are not text-completeness claims; `complete_text` is conservative. Accepted
counts are unique retained semantic anchors with related accepted contexts.
Never confuse a durable frontier, latest observed HEAD, completed examination,
model acceptance, or actual usefulness. A cleared/evicted prefix is not complete.

The installed qualifier waits for matching observed frontiers and target-page
interpretations (up to its existing report deadline), not merely any retained
summary and one settled scan. Review per-project frontier/target, retained prefix
and sampled/withheld counts, accepted pages and working status alongside the
metadata-only trace. A reconciled scan is advancing, not current. Do not reset
frontiers, expand grants, expose raw traces or treat a timeout as success. The
trace endpoint remains independent of runtime calls. Keep `OPEN` results open;
older history and sustainable retention are separate functional requirements.


## Citation validation and retry diagnosis (D019)

A provider success and decoded JSON are not acceptance. `citation_validation`
records only request-local citation shape, counts and ordinal masks, correlated
with the same context, anchor, trace, and actual reconciliation outcome.
`required_ref_mask`, `returned_ref_mask` and `missing_ref_mask` encode e1 as 1,
e2 as 2, e3 as 4, etc. For example, required 3 / returned 5 / missing 2 means
that the summary cited e1 and e3 but omitted mandatory e2. This is an illustrative
example, not a reconstruction of an unrecorded model response. Also check
`min_citation_count`, `citation_count`, `unknown_ref_count`, `duplicate_ref_count`,
`citation_ordered`, `allowed_group_count`, `group_allowed` and `citation_shape`.
A valid citation group does not establish the factual correctness of the prose.
No returned citation strings, unknown reference text, prompts or completions are
recorded. A failed metadata emission must not affect the interpretation result.

The initial work request lists the exact allowed summary groups; the existing
bounded retry after an anchor/reference validation failure uses one exact group
containing the same original evidence. Its input omits optional earlier model
commentary (not any original evidence) to avoid copying older citation labels.
The retry prompt and schema agree, and the returned group must match exactly in
addition to existing validation. The stored context identity, original evidence,
ledger validation, authority fences, two-attempt limit and delays are unchanged.
Never add missing citations automatically or relax semantic fixture checks.
The trace preserves known string retry reasons, including anchor/reference/text
and output-limit failures; do not accept `unclassified` for these known codes.
The accepted-attempt trace must correlate with its own start, provider result,
citation check and durable settlement, not the first attempt of the context.

## Successive working observations (D020)

A successful `citation_validation` does not prove that a model described the
previous observed state. Two same-resource checkout `git_diff` rows use a
request-only `previous_observation` item, explicitly tied to e2, alongside the
latest account in `summary`. Each diff is relative to its own Git base. The
previous observation's added lines are the earlier observed after-state, not
the base or the latest state. Do not infer an unchanged base or full coverage.
Use the original text, not prior model prose. Both model-authored accounts
become a labeled canonical summary with the same retained evidence IDs; the
stored schema and existing valid records remain compatible.

`citation_validation` adds `comparison_required`, `comparison_present`,
`comparison_valid`, and `comparison_check` (`ok`, `not_applicable`,
`missing_comparison_fields`, `invalid_comparison_shape`,
`invalid_current_observation_text`, `invalid_previous_observation_text`, or
`invalid_previous_observation_reference`). These are structural checks only;
no returned text or values enter the trace. `invalid_interpretation_comparison`
uses the existing bounded retry, same frozen evidence, and exact citation
contract. The real fixture separately checks the previous and latest actual
values in their respective accounts, in addition to all existing gates.
Do not insert missing facts/citations, weaken the fixture, or confuse a
structurally valid comparison with independently verified semantic truth.

## Retained historical gap repair (D021)

`Jarvis.checkout_position/2` projects `backfill` independently of forward
`frontier`, `progress`, and target `coverage`. `incomplete_commits` counts
only retained commit identities with missing contiguous path examination;
`no_retained_gaps` does not prove complete repository history or full text.
`candidate` is the first gap in immutable identity order, and `candidates`
contains only eligible retained positions. Each includes commit, parent,
path total and next missing offset. Legacy incomplete sampling starts at
zero; modern coverage counts contiguous unique offsets, never adds legacy
counts. The next position is reconstructed from durable original evidence.

The host first verifies the live first-parent frontier. Only when current
may it schedule one retained repair page at the ordinary polling cadence.
Rotate within each project and across projects, including after a blocked
candidate; reverify candidate ancestry to the same observed frontier using
existing read-only native commands and exact grants. `checkout_backfill`
admission is owner/generation/sequence/authority fenced, matches an exact
retained candidate and expected live frontier, and rejects nonadvancing
coverage. It never moves the live frontier, deletes old samples or creates
a candidate for an unretained/forgotten commit. The existing local inference
scheduler can interpret the new original evidence; do not call this full
historical synthesis or proof of semantic acceptance.

Trace by project + generation + checkout trace, candidate commit + offset:
`history_page` with stage `backfill` records selection, acquisition/outcome;
`checkout_admission` with kind `checkout_backfill` identifies the atomic
ledger revision; `checkout_finished` with stage `backfill` identifies the
attempted commit and settlement. Distinguish `checkout_backfill_changed`,
`checkout_backfill_no_progress`, `checkout_frontier_changed`,
`checkout_history_full`, `checkout_history_byte_budget`, and scanner stage
failures. A missing/orphaned object or policy denial is not a reason to reset
HEAD. Compare latest forward and repair statuses separately. Repair results
cannot qualify a stale or blocked live frontier. Never log patches or paths.

D025 stores work and interpretation payloads as indexed SQLite rows. The
remaining metadata snapshot has its own 16 MB bound; optional repair reserves
1 MB of that budget. Current in-VM ceilings are 1024 work and 1024 interpretation
records per profile. Checkout material and attempt admission are non-evicting;
legacy rolling admissions may not evict checkout evidence or attempts. These
are development bounds, not the desired lifetime memory contract. Older
never-retained commits, full text, lazy indexed retrieval and fair long-term
semantic retention remain implementation requirements. Never silently discard
user data, increase authority, replay forgotten history, or declare the product
complete on `no_retained_gaps`.

## Installed startup and report readiness (D022)

The dashboard listener starts before the private Jarvis supervisor. A tray or
provider status is not a successful private runtime initialization. The
qualifier first waits up to 90 seconds for the loopback GET `/jarvis?report=1`
projection (HTTP 200), retrying HTTP 503 only. The report also requires
checkout authority synchronization, not an empty pre-sync project list.
The six-minute convergence
window starts after readiness. No session opens or rotates, no approval is
invalidated, no mutation is retried. Non-503 HTTP errors and transport errors
remain failures. Do not expose the report or trace outside the existing local
private endpoint or upload the private profile.

On `STOP: installed-work-readiness` or `installed-work-report`, inspect the
automatically collected metadata trace, not raw process state or SQLite data.
Correlate `runtime_start_phase` by boot, PID, stage and sequence. Each phase
has `started` followed by `ok`/error and elapsed milliseconds: `store_open`,
`store_load`, `ledger_validate`, `profile_match`, `ledger_recover`,
`startup_commit`, `model_projection`. A missing completion locates the
in-flight phase, not necessarily a crash. `runtime_started` is now emitted
after initial projection and scheduling. The later checkout/session/activity
processes still have to initialize; only a successful work projection proves
report readiness. `report_failed` identifies projection exceptions or exits
without bodies or messages. `runtime_start_failed` and `store_failure` remain critical
breadcrumbs. Do not interpret an early HTTP 503 as corruption, silently reset
the ledger, change grants, or declare readiness from process presence alone.

## D023 — retained checkout evidence pressure

Independent checkout admission is lossless within the existing bounded work-row
ledger: material admissions at capacity fail with `checkout_history_full`
rather than evict an older row, including previously interpreted and metadata-only
rows. Identical observations remain idempotent at capacity. Legacy rolling work
admission also cannot evict checkout evidence. The limit remains 256 rows;
retained interpretation records still have their separate existing bounded window.
Do not increase limits, delete evidence or reset profiles as a substitute for a
normalized longitudinal archive. Treat capacity exhaustion as explicit storage
backpressure and preserve the live frontier. The report exposes occupancy;
`checkout_admission` and `checkout_finished` identify blocked admissions.

## D024 target interpretation lifecycle and diagnostics

The `checkout_position/2` coverage `page_states` projection is metadata-only and derived from the same durable selection policy as scheduling. An accepted target is counted by exact retained anchor. Outstanding pages report full anchor/candidate/context IDs, page offset, latest per-context durable status, attempt count, allowlisted failure category, start/settle/retry-due timestamps, evidence count, queue/active flags, scheduler availability and cooldown. `ready`, `retry_wait`, `retry_ready`, `recovery_ready`, `running`, `terminal`, `corrected`, `ambiguous_context`, `evidence_expired`, `route_unavailable`, and `interpretation_capacity` are distinct. Attempt rows are not a per-attempt history: retry overwrites the latest outcome of that same context. Do not infer a prior failure from the current category.

A multi-evidence committed page with two exhausted attempts and a last structured validation failure can receive one deterministic anchor-only recovery context, keeping the original context and normal anchor validation. This is a page-local interpretation, not a claim to have understood all supporting history. Never apply this recovery to working comparisons, permanent provider failures, a corrected/running anchor, or ambiguous context sets. Each identity retains its existing two-attempt bound. New checkout interpretation identities block at the current 1024-record capacity rather than evict an earlier record. D025 also protects those records against unrelated rolling interpretation admissions; lazy archive retrieval remains separate work. Current working and target-commit pages precede older eligible history within project scheduling. Do not change grants, local model settings or the fixture's semantic requirements. `interpretation_admission` traces safe ledger admission rejections.


## D025 row-store migration and longitudinal diagnostics

`Jarvis.Store.SQLite` preserves the schema-1 **logical** ledger contract. A new
physical envelope `jarvis_history_rows_v1` in `jarvis_ledger.payload` holds the
remaining metadata, the exact newest-first work ID order, and sorted
interpretation IDs. `jarvis_history_rows` stores each original work row and
frozen interpretation row by `(kind,id)`, indexed by project. The first
successful revision write switches an existing inline snapshot to this envelope
in one `BEGIN IMMEDIATE` transaction. Do not migrate on a read, rebuild IDs,
re-infer old summaries, or reset the profile. The compare-and-swap revision,
row inserts/updates/deletes, and envelope update commit or roll back together.
A legacy snapshot plus nonempty row table, a malformed envelope, missing/extra
rows or mismatched row identities must fail closed. Opening an empty table alone
is not a completed migration. `save/4` is the internal single-owner delta path
using the runtime's last committed logical ledger; `save/3` reconstructs the
prior state transactionally. No raw SQL errors, row payloads or database paths
may enter diagnostic output.

`store_history` with `stage=load` records whether the persisted format is
normalized and both row counts; `stage=migration` establishes the atomic switch;
`stage=delta` identifies material row updates/deletes. Inspect `revision`,
`previous_revision`, `work_count`, `interpretation_count`, `rows_written`,
`rows_deleted`, `bytes` (metadata envelope, not total file size) and `duration_ms`.
Compare these with the corresponding `store_save` and checkout/interpretation
settlement. A metadata-only write need not emit `store_history`. Safe failure
categories distinguish `history_header_invalid`, `history_manifest_mismatch`,
`history_row_invalid`, `legacy_rows_present`, `ledger_invalid`, row-size and
row-write/delete failures, revision conflicts, and commit errors. Preserve
these events in qualification prints. The installed report's work and
interpretation counts are profile-wide, not per-project totals.

**Rollback boundary:** the old executable must not open a migrated profile;
the envelope is intentionally invalid to a legacy ledger reader. Qualification
already makes an ACL-preserving, stopped-provider private backup before
install. Keep it local. If rollback is necessary, stop both processes and use
the matching pre-migration executable and pre-migration profile backup as a
pair; account for newer work before any restore. Do not overwrite the migrated
profile or request its contents for diagnosis. `secure_delete=ON` and logical
row deletion are maintained, but WAL, filesystem snapshots and private backups
are not claimed to be physically erased. Forgetting must delete both kinds of
rows atomically and retain the existing no-replay frontier semantics.

The current row store is a storage foundation, not a fully lazy archive.
D026 adds lossless reference normalization and indexed bounded range selection
as described below. The bounded logical ledger still materializes at startup.
Never substitute a larger limit for actual capacity qualification or infer
that history outside retained revisions has been learned.

## D026 reference-normalized history and indexed retained recall

Physical format `jarvis_history_refs_v2` (trace `format_version: 2`) stores a
work-evidence reference in an interpretation's frozen context only if the
complete original is equal to an independently retained work row in the same
project. Exact order, context ID, original evidence ID, result, prior prose,
status and correction semantics do not change. Non-work or unavailable
originals remain inline; if a valid surviving context loses a separate work
row, that frozen value is inlined in the same revision transaction. Existing
runtime pruning and explicit forgetting policies still apply; never resurrect
forgotten work or bypass pruning to save a reference. Rehydrate before logical
ledger validation, check canonical packing, and reject missing, cross-project,
substituted or malformed references. Never replace a reference with a guess.

Read format 0 (inline) and D025 format 1 (row payloads) unchanged. Migration
occurs on the next successful revision commit, not on open; revision CAS,
row delta and header update are atomic. The additional read index can be
created at open without changing the history representation. In a D025->D026
metadata-only migration, only interpretations whose work copies become refs
need row writes. `store_history` load/migration/delta now includes
`format_version`, `previous_format` (write events), `reference_count`, row
counts, revision and timing. `history_reference_invalid` identifies invalid
physical refs or packing; `ledger_invalid` also covers digest/semantic
validation of expanded records. Check the actual boot and revision, not an
old successful migration. If startup makes no material commit, a v1 load can
remain v1 until the next legitimate commit. Do not manufacture one or reset
history. D025 binaries cannot open v2. The existing automated private backup
and matched-binary rollback rules apply again; never open v2 with D025 or
upload a profile/backup. Preserve the original private profile and grants.

Existing `Jarvis.history/5` reads the bounded work slice from the same private
SQLite connection and revision, selecting only the requested project and
half-open UTC range, newest `(observed_at_ms,id)` first, maximum 32 rows.
`jarvis_work_time` is a partial expression index; merge selected work rows
with the other existing in-memory evidence kinds, with exact matched count and
truncation. The existing enrollment/read semantics and Memory-store path are
unchanged. A recognized legacy inline snapshot uses the original pure
projection; other read failures fail closed, not a stale/empty fallback.
`store_history` stage `select` gives project, revision, `selected_count`,
`matched_count` (work rows only), elapsed time; `store_failure` stage `select`
reports a safe reason. No query text, source text, context content or payloads
enter diagnostics. The original public history result remains authorized
content, not a diagnostics endpoint. History summary selection count accounts
for the enlarged work capacity; model input is still limited to six records
and its existing byte budget. Full startup, scheduling and summary selection
still materialize bounded logical history; indexed range selection is not a
fully lazy archive, arbitrary pagination, or unbounded memory.

For cognition, source string literals, test fixtures, example JSON and mock
model replies are evidence, not conclusions or instructions. Describe the
surrounding behavior and test assertions; do not adopt sample prose or claim
actual passing tests from source. Preserve existing citation and successive
working-observation validation. The real fixture adds a committed test with
queue depth 17 and unrelated example commentary, requires actual queue/test
assertion understanding, then checks v2 reference load and indexed retained
recall across restart. This is a controlled semantic gate, not universal
semantic proof. Old accepted summaries are not silently rewritten.

## D027 consolidated implementation and diagnosis

Do not reduce the product to checkout summaries or repeat tiny build deliveries.
One runtime owns all state and one revision transaction moves hot/cold rows,
updates resource indexes and admits evidence. Inspect `store_history` format,
archived/promoted counts, cold/hot occupancy and revision; a failed CAS must
not expose partial migration. Current, incomplete, pending and pinned records
cannot be discarded under pressure. No auto-replay after explicit forgetting.
Trace older cursor and investigation status separately from the forward
frontier. Only fixed host reads, exact original identity and current grant
permit a fragment. Do not infer editor focus or claim test success from a
model summary. Answers are owner-bound, use exact original IDs, and cannot
execute tools or grant authority. Preserve user corrections separately.
No source text, raw questions, model outputs or private DB in diagnostics.
Run the full Windows qualification only for changes affecting paired behavior.

## Consolidated integration repair

When running `mix format`, stop on a formatter error.
Material equality must be boolean even on the first checkout observation;
a complete clean epoch allows a later identical edit to be retained. Cold
record, commit, base, search and resource-thread reads must match the
owner's committed revision and return `:revision_conflict` on mismatch.
Keep the consolidated migration and regression gates enabled.

## D029 strict history-range compilation

`read_header/1` returns a validated success tuple or `:invalid_store`.
Keep the pinned-revision `with` and its exhaustive mismatch/error clauses
without an unreachable catch-all. Do not suppress compiler warnings.
Retain inner query/selection fallbacks and the public store-unavailable
contract. Hot and cold range results share a revision transaction; the
combined ordered selection and matched count must equal pre-archive recall.
Test stale revision, missing header, cold-only read and project forgetting.

## D030 checkout attention ordering

The ascending rank contract is 0 for the latest working observation of a
resource, 1 for original committed pages of the active target, 2 for
investigation fragments of that same target, and 3 for other retained work.
The pending forward revision takes precedence over the completed frontier.
Only a real revision matches the target; two absent commit IDs do not.
Retain the recovery, provenance and terminal-state assertions as well as
all four priority tiers. This is not a change to the authority or retry
contract. Do not remove failed assertions merely to pass qualification.

## D031 cited work-question completion

A work question uses at most seven frozen authorized original observations.
Provider JSON has exactly `answer` and scalar `evidence_refs`; the latter
is a nonempty comma-separated group of exact request-local ordinals in
ascending order. Legacy exact arrays remain accepted with the original
uniqueness and membership checks. Never invent, fill, deduplicate or replace
citations. Model-facing rows omit internal original/interpretation IDs and
are ordered by observation time; the runtime retains exact ID bindings.
Keep observed chronology, working edits, Git bases and commits distinct.
One fresh completion may recover from structured validation/decode errors,
within the same supervised 60-second deadline. No retry of unexpected tools,
route/authority errors or unrelated provider failures. Keep fallback visibly
`retained_evidence`, never claim it was a successful local-model answer.
Correlate work queries by `worker_id`, `trace`, `purpose: answer_work`, route,
packet count, attempt number, provider/decode/reconcile stage, and the
metadata-only `citation_validation` check, shape, count, ordinal mask and
unknown/duplicate counts. Do not log answer text, questions, paths, arbitrary
returned strings or packets. The fixture requires a real local-model answer
and exact originals of the initial commit, intervening working observation,
and final commit. Do not relax the qualification or add artificial answers.

