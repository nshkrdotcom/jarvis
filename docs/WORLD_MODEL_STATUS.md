# Jarvis — living world-model implementation status

**WM-05 | 2026-12-07 | portable Jarvis | portable fixture qualified**

Update this file in place each iteration. Scope is the full world-model
specification (`0001_the_big_design.md` in the user's brainstorms checkout).
This is the status authority, not a substitute for observed build evidence.
See [WORLD_MODEL.md](WORLD_MODEL.md) for implemented contracts and
[QUALIFICATION.md](QUALIFICATION.md) for the lean runbook. Menu Nook is out
of scope for this portable series.

## 1. Baseline and working process

- Input `jarvis-20261207-202725-90f1c51.zip`, pushed user HEAD
  `90f1c51cbe3981653e1d3246298ee7a17c96ee88`, Git tree
  `e202e3be580b9b1191f703c8d1bb66363a897573`. Reconstructed tree matches.
  WM-04 portable source, real Git/SQLite, local Ollixir and packaging qualified.
  WM-05 portable host qualification passed.
- User owns commits, overlays and actual host execution. Root is
  `~/p/g/n/jarvis`, private scratch `/tmp/jarvis`. Actual host is WSL2,
  Elixir 1.20.5 / OTP 29, Mix 1.20.5, Git 2.53.0. Preserve the `~> 1.18`
  package requirement, existing root Blitz tasks, poncho source layout,
  and dependency locks. No publishing or Windows changes in this pass.
- One runtime owner, one SQLite ledger, existing supervised workers and
  local-only background inference. No new dependencies, daemon or DB.
- Each iteration: verify incoming source, retain earlier measured evidence,
  make useful integrated changes, update this table and runbook, explicitly
  identify pending qualification. Do not count test declarations as passes.
  Full tracked-source ZIP overlays; no source deletions this iteration.

## 2. Scope ledger

**Q** = observed qualification at stated revision; **S** = implemented
source, current revision needs execution; **P** = partial; **N** = absent.

| Full design | Status | Implemented / remaining |
| --- | --- | --- |
| 00 Baseline | Q | WM-04 qualified; WM-05 compilation, tests and staging pending. |
| 01 Continuous maintenance | Q/P | New source-bound resource observations and semantic history; sustained workload pending. |
| 02 Local interpretation | Q | WM-04 live local cognition passed; WM-05 preserves the route and extends local recall. |
| 03 Questions/acquisition | Q/P | Exact question-revision reviewed resource reads and candidate evidence; general planning and semantic deduplication pending. |
| 04 Goals/tasks | Q/P | Frozen selected task context in resource history; inferred dependencies/progress pending. |
| 05 File-aware understanding | Q/P | Active enrolled revision reports and material metadata history; native adapter and broader acquisition pending. |
| 06 Visual context | N | Separately consented selected visual context, temporary image lifecycle, multimodal adapter/route, evidence association pending. |
| 07 Longitudinal agent | Q/P | Bounded time-range history and deterministic consolidation; managed read retention; broader historical synthesis and other job retention pending. |
| Other modalities | N | Editor/browser/audio and cross-modal identity unresolved. |
| Native presentation | Deferred | No Nook changes. Windows transport/consent, real UI/tray and release acceptance remain unqualified. |
| Performance/privacy | Q/P | Independent resource freshness, bounded metadata, replay-safe managed read retention; actual workload and OS controls pending. |
| Package | Q | WM-04 Hex and Weld 0.20.4 passed; WM-05 fresh staging pending. |
| Maintainer dependency | Q | Published Weld 0.20.4 uses patched Hex Core 0.22.0. |

## 3. WM-04 functional delta (historical)

### Corrective work

- `Intent.apply/4` create command: remove only the unreachable catch-all in
  `with ... else` flagged by Elixir 1.20.5. Keep duplicate and explicit
  error branches and validation. No weakening of warnings-as-errors.
- Use `Interpretation.schema(context)` for actual requests. Restrict short
  citations to exact available refs; prompt includes exact refs and JSON
  shape. Remove full opaque digests from model input, retain real evidence
  identities in the frozen context. Existing strict validation is preserved.
  Categorize rejection as shape/text/reference/anchor/JSON/provider/tool-call
  error, without persisting raw model responses. Historical two-field
  results still validate; new accepted results include bounded questions.
  The subsequent WM-04 host gate qualified actual Ollixir admission.

### Enrolled resource loop

- Pure `WorldModel.Resources` owns additive ledger `resources` (max 128
  across profile). Host chooses opaque resource ID, kind (`document`, `file`,
  `workspace`), non-path label (<=128 bytes), positive monotonically
  increasing revision. Host must verify its actual resource mapping and
  version. Same revision sample is idempotent; older revision rejected.
  Observing new revision requires running mode; enrollment is trusted config.
- Trusted API: `enroll_resource/6`, `observe_resource/4`, `resources/2`,
  `prepare_resource_read/4`, `forget_resource/3`. Resource IDs unique in
  profile, project isolation checked. Forget requires pause.
- New `resource.read@1` capability takes exact `project_id`, `resource_id`,
  `revision`; requires host executor optional `read_resource/5` and deliberate
  preview confirmation. Not included in model workflow catalog or automatic
  execution; no arbitrary paths/commands. Host owns actual read authorization,
  bounded acquisition and revision check. Return exactly `%{"revision" => n,
  "text" => excerpt}` with valid UTF-8 text <=2048 bytes, nonempty. Jarvis
  does not read filesystem itself. It checks result again on settlement.
- One in-progress read per exact target revision. Old approvals fail when
  revision changes; late results cannot enter newer knowledge. The accepted
  excerpt and receipt commit together, with operation ID and frozen selected
  task at dispatch. Metadata/excerpt are distinct evidence; `resource.last_reported`
  is historical, not a live verification claim. Current reported revision
  without excerpt creates a stable derived gap and reviewed suggestion;
  correlated receipt resolves the gap. Automatic `interpret_resource` uses
  same local-only attention worker/limits. No new inference on metadata alone.
- Revision advance deletes old excerpt and dependent interpretations and
  question answers, not a complete resource history. Clear history removes
  excerpts/knowledge but keeps registry; project deletion removes registry;
  forgetting a task drops excerpts containing its frozen context. Resource
  forgetting tombstones associated jobs, preserving duplicate prevention.
  Native host revocation must also invalidate its resource mapping. Logical
  deletion is not a claim about backups or forensic erasure.

### Model questions and recall

- Structured result now accepts up to three evidence-linked questions, each
  with bounded text and references. Each stable question ID binds the original
  interpretation and candidate. They are tentative model knowledge, not
  user obligations or tool commands. Exact duplicate items coalesce; no
  semantic dedup across different contexts yet.
- `revise_model_question(server, project, id, expected, fields)` applies
  trusted user resolution/deferral/reopening. Expected revision 0 for a
  new question, `fields` exactly `status` and `resolution`; resolved text
  <=512 bytes, nil otherwise. Answer evidence is user asserted and resolvable
  in the view. Corrections suppress original candidate questions; evidence
  pruning/deletion removes dependent questions and answers. Accepted questions
  survive SQLite recovery. User answers do not trigger a recursive model loop.
- Local world brief includes bounded resource and question-answer evidence,
  prioritizes explicit/model questions, and consumes accepted interpretations.
  Continuation includes recent resource metadata and open questions; legacy
  cloud disclosure fields do not include new excerpt or task content.

## 3a. WM-05 functional delta

- Add canonical `resource` observation on an active source generation and
  project, with enrolled resource ID and exact current positive revision.
  `Jarvis.Host.Stream.resource/3` sends a serialized report; nil/nil clears
  it. No path, title, raw input or content is acquired from the source.
  Coarse samples do not refresh resource freshness. Idle, task-context
  change, disconnect, pause, expiry, source gap and revision mismatch clear
  or invalidate the active projection. Identical samples renew freshness
  without adding history or changing the semantic revision.
- Add bounded `resource_history` to the existing schema-1 ledger. Retain
  up to 128 superseded revision metadata records and 128 material resource
  focus reports per profile, independently. Focus reports freeze selected
  user task/goal context. History is not a duration claim or proof of work.
  Superseded text and dependent interpretation still invalidate. Task and
  resource deletion prune associated history. Restart restores history,
  never live resource focus.
- `prepare_question_read/5,6` binds host-chosen resource and revision to an
  open user/model question identity and exact revision. The existing preview,
  consent, worker and settlement checks remain authoritative. Revalidate
  question at confirmation, dispatch and receipt admission; changed question
  rejects late results. Retained reviewed excerpts appear as candidate
  evidence (at most two per displayed question), not verified answers.
  Explicit user resolution remains necessary. A previously acquired excerpt
  is not reread or silently rebound to another question.
- `history/4,5` projects retained episodes, scans and resource evidence over a
  half-open UTC millisecond range, at most 32 records, with matched-retained
  count and truncation. Deterministic consolidation summarizes only selected
  records and explicit task associations. Source-duration sums are not
  elapsed time (overlaps are not merged), progress or productivity. Local
  historical brief and continuation consume bounded selected evidence; no
  automatic interpretation on metadata/focus-only observations.
- `prepare_resource_read/3` and `prepare_question_read/5` allocate monotonic
  durable `wm-read-` operation IDs. The prefix is reserved for runtime IDs;
  explicit caller IDs remain supported outside it. Never reuse allocated IDs,
  even after denial, expiry, restart or deletion. Retain the latest 128
  unpinned terminal managed reads plus all pending/running reads and current
  excerpt-supporting receipts. Old caller-assigned IDs/tombstones remain
  protected at the existing 4096-job ceiling. This is rolling retention for
  reviewed reads, not general job compaction or an unbounded history.
- Four new behavioral scenarios cover source sequencing/freshness, task
  transitions and revision history across SQLite restart, user/model question
  binding and stale results, and bounded metadata/job retention with pinned
  evidence and never-reused IDs. Source inspection and archive integrity only;
  no BEAM runtime is installed in the delivery environment. No new locks or
  dependencies; production host adapter, real WM-05 model smoke, sustained
  workloads and visual context remain pending.

## 4. Actual qualification history

### WM-02 (user host, commit 362d5afa85669efec538f52708e970df825f76b4)

- `/tmp/jarvis/wm02.IzYMxMhL/qualification.log`: locked setup, formatting,
  warnings-as-errors compile passed; 11 focused tests passed; full release
  quality 43 passed, 1 excluded; real Git/SQLite smoke 3 passed. Clean tree,
  unchanged locks. This does not establish WM-03 or WM-04 success.
- `/tmp/jarvis/wm02-real.C02X7FOr`: independent fresh stage compiled 34 files,
  test 43 passed/1 excluded, production compile and `mix hex.build` passed.
  Hex checksum `d2b7197048a3b6bd2799eea68147982f36ec474a6635abf8b1398fe91cd50cc4`.
  Weld setup passed, verify failed exit 3: `source inventory missing mix.lock`.
- Ollama 0.33.1 reachable at loopback; selected installed local candidate
  `esc-qwen3:14b-nothink`, Qwen3 14.8B Q4_K_M, num_ctx 8192, num_predict
  1024. RTX 5060 Ti reported 16311 MiB VRAM, 4577 MiB used before load.
  Consumer compile passed, health `{:ok, :ready}`, locality `:local`, schema
  capability supported, SQLite active. Automatic `interpret_episode` on
  synthetic 1252 ms interval attempted and settled failed after ~12.5 s with
  reason `invalid_interpretation`, result nil. No accepted local interpretation,
  no actual response body captured; cause cannot be established from this log.
  Scan and restart phases of that real model consumer were not reached.

### WM-03 (user host, e2f0fc6)

- `/tmp/jarvis/wm03.rYNceT8B/source.log`: locked setup passed; compile failed
  exit 1 due to redundant `_ -> {:error, :invalid_intent}` in
  `Intent.apply/4` at line 163. Runtime-dependent gates deferred, zero
  WM-03 tests executed. Formatter made no changes; clean tree.
- `maintainer-update.log`: fetched dependency graph, `mix deps.update hex_core`
  completed without changing lock. Weld 0.20.3 constraint `~> 0.21.1` excludes
  0.22.0; known vulnerable 0.21.1 remains locked. Both advisories
  EEF-CVE-2026-141137 / CVE-2026-141137 and EEF-CVE-2026-141265 /
  CVE-2026-141265 remain open. Latest version availability was reported by
  user's Hex resolver, not independently checked for a fix. Need separately
  reviewed compatible Weld release or tested explicit override; do not invent
  locks or use vulnerable authentication/publication flows.

### WM-04 (delivery environment)

No Elixir/Erlang/Mix binaries and no successful dependency retrieval here.
No formatter, compilation, ExUnit, live Ollama or Weld execution claimed.
One new integrated scenario in `world_loop_test.exs`: actual temporary
SQLite and disposable file, trusted fixture read, mocked local structured
model, stale approval, durable question answer, restart and late read result.
Two WM-03 integrated scenarios remain to execute. Expected inventory is 46
normal test declarations plus one real-checkout opt-in (not a pass count).
ZIP is complete tracked source only; no Git metadata, dependency/build output,
profile databases or local credentials. No source deletions or lock changes.


### WM-04 final host qualification

- Qualified runtime baseline: `123ef7c92ec2efce878a94bb621f61784bd98b89`.
- Elixir 1.20.5 / OTP 29 on WSL2.
- Source release quality and real Git/SQLite smoke passed.
- Actual local Ollixir episode, scan and resource cognition
  passed using esc-qwen3:14b-nothink.
- Reviewed acquisition, task context, recall and restart passed.
- source: Result: 46 passed, 1 excluded.
- real-git: Result: 3 passed.
- hex-package: Result: 46 passed, 1 excluded.
- Weld 0.20.4 published, signed registry and archive verified.
- Jarvis now uses the normal Weld dependency without overrides.
- Hex Core 0.22.0 addresses both prior dependency advisories.
- Maintainer dependency audit and final Weld verification passed.
- Final independent Hex build passed; no Jarvis publication.
- Runtime source and application dependency lock unchanged.
- Functional evidence: `/tmp/jarvis/wm04.hxgtCXKG`.
- Final qualification evidence: `/tmp/jarvis/wm04-complete.ebBuM8l4`.
- Production Windows integration and sustained workload pending.

## 5. Next iteration

First qualify WM-05 on the user host: locked setup, format, warnings-as-errors,
new integration tests, full release quality, real Git/SQLite, existing live
Ollixir consumer, fresh Weld stage and independent Hex build. No publishing.

Next operating slice: evidence-driven continuation and acquisition suggestions
from durable questions, broader safe operation retention, task dependencies and
user-confirmed progress, sustained workloads; then selected, separately
consented visual context with a bounded host adapter and local multimodal
route. Do not replace the qualified world loop or expand native scope before
portable contracts are stable.

## 6. Invariants / self-maintenance rules

Independent continuous world maintenance; no inference on unchanged state;
evidence, user assertions and model interpretation separate; conservative
freshness and scope; no unsupported completion claims; one authoritative
store; commit before durable success; local-only background, bounded worker
and queue; explicit capability authority; no late result resurrection;
correlated receipts; native pause independent. Preserve source and dependency
contracts. Each iteration updates the baseline, scope table, implemented
behavior, observed evidence and next smallest operating slice. Never substitute
source ZIP or test declarations for actual qualification.

### WM-05 host qualification — 2026-12-08

- Renamed resource_binding helper to avoid Kernel conflict.
- Four focused tests passed.
- Release quality: 50 passed, 1 excluded.
- Development and production compilation passed.
- Real Git/SQLite and local Ollixir regression passed.
- Fresh Weld verification and Hex construction passed.
- Dependency locks unchanged.
- Native integration and sustained workload remain pending.
- Final evidence: `/tmp/jarvis/wm05-final.DqPfC62j`.
