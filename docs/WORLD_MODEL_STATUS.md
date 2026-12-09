# Jarvis — living world-model implementation status

**Current cross-repository source: D027 consolidated (D026 included).**

[WORK_MEMORY.md](WORK_MEMORY.md) documents the current connected work agent:
forward and reverse history, cold archive-v3, typed evidence investigation,
resource memory, local questions/citations/corrections, and verification.
The earlier portable WM status below is historical. The latest executed
installed baseline is D025, not D027. D027 is a single cumulative overlay
against D025; use the Menu Nook integrated qualifier after both commits.
No separate setup or new grant is required for the existing enrolled profile.


**WM-16 | 2026-12-08 | portable Jarvis | portable fixture qualified**

Update this file in place each iteration. Scope is the full world-model
specification (`0001_the_big_design.md` in the user's brainstorms checkout).
This is the status authority, not a substitute for observed build evidence.
See [WORLD_MODEL.md](WORLD_MODEL.md) for implemented contracts and
[QUALIFICATION.md](QUALIFICATION.md) for the lean runbook. Menu Nook is out
of scope for this portable series.

## 1. Baseline and working process

- Sole input `jarvis-20261208-134846.zip`, archive commit
  `3ce582381241cde4ffe48a6dbacf172515c3df87`. ZIP integrity verified;
  no older archive used. WM-15 host qualification recorded 81 tests passed,
  one excluded, real Git/SQLite, local cognition, periodic synthesis and
  guarded acquisition, Weld and Hex. Accelerated workload: 1280 operations,
  48873 ms, p95 85 ms, 130 retained jobs, four SQLite restarts. Actual
  real-clock smoke: 126752 ms, one accepted summary, one unchanged period,
  timer admission lag 1 ms, unchanged-period lag 6 ms. No eligible installed
  local vision model.
- WM-16 host gates passed; delivery environment has no BEAM.
  Preserve all four dependency locks and the existing local-only boundary.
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
| 00 Baseline | Q | WM-16 portable release quality passed. |
| 01 Continuous maintenance | Q/P | Accelerated workload and two real-clock periods qualified; multi-day and native soak pending. |
| 02 Local interpretation | Q | Actual local episode/scan/resource regression and unattended real-clock history synthesis passed. |
| 03 Questions/acquisition | Q/P | Exact-frame preparation, guarded reviewed reads and retained candidate evidence qualified. |
| 04 Goals/tasks | Q/P | Task-specific next steps, prerequisite guards and question assistance qualified; readiness advisory. |
| 05 File-aware understanding | Q/P | Task resource revision distinctions and excerpt invalidation qualified; native adapter pending. |
| 06 Visual context | Q/P | Inert selection boundary qualified; runtime image transport blocked. Direct synthetic probe: not_run_no_eligible_local_model. |
| 07 Longitudinal agent | Q/P | Leased presentation cache, exact-frame review and unattended periodic synthesis qualified; multi-day and native soak pending. |
| Other modalities | N | Editor/browser/audio and cross-modal identity unresolved. |
| Native presentation | P | Portable presentation adapter qualified; native transport, consent, actual UI and release remain unqualified. |
| Performance/privacy | Q/P | WM-16: 1280 reviewed operations, 49103 ms, p95 85 ms; multi-day/native soak pending. |
| Package | Q | Fresh WM-16 Weld and Hex construction passed. |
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
  evidence and never-reused IDs. The subsequent WM-05 host qualification passed
  (see below). No new locks or dependencies; production host adapter, sustained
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

### WM-06 source delta

- Add additive schema-1 `task_plans` (at most one per enrolled task, max 256).
  Explicit user revisions replace sorted unique prerequisites (max seven)
  and optional user-asserted progress (max 512 bytes, one to four exact
  retained evidence IDs). Reject cross-project links, cycles, stale revisions,
  and deletion of a prerequisite still referenced by another plan.
- Advisory readiness is computed from explicit task status and direct
  prerequisite completion. It never changes task status, dispatches work or
  treats source activity as proof of completion. Readiness references current
  user task evidence; progress references only task-associated closed episodes,
  retained resource focus and current reviewed excerpts. Lost evidence removes
  the entire note and advances its plan revision. Clear history and task/resource
  deletion therefore cannot leave dangling progress claims.
- Recommend up to eight missing resource excerpts for open user questions with
  an explicit task and retained resource focus history. Include historical
  association and current metadata evidence. This is a heuristic, not a claim
  of relevance or permission. No model-generated target or autonomous read.
- Add durable `acquisition_plans` (max 128), keyed by exact question identity,
  question revision and resource revision. Host can save, discard and prepare
  a plan. Preparation uses the existing question-read preview and confirmation
  path. Saving or discarding a suggestion never executes/cancels an operation.
  Changing question/revision, reading the resource or clearing its project
  history prunes stale drafts; restart retains only still-valid drafts.
- Include plans and support in world-model graph and change feed; selected
  plan context in bounded local briefs and continuation. Legacy cloud disclosure
  remains unchanged. Existing automatic attention and managed read retention
  remain unchanged. Three integrated behavioral tests cover SQLite recovery,
  dependency cycles/readiness, evidence invalidation, recommendation, reviewed
  draft execution and stale revision rejection. These are test declarations,
  not observed passes. This environment lacks BEAM.

### WM-07 source delta

- Reuse the durable `wm-read-` namespace and monotonic serial for reviewed
  scans as well as resource reads. `prepare_world_scan/2` allocates an ID;
  `prepare_world_scan/3` retains explicit caller IDs. Both require exact
  reviewed confirmation. No automatic acquisition or additional effects.
- Compact terminal managed read-only jobs across both kinds: 128 unpinned
  plus current excerpt-supporting receipts, latest retained scan attempt
  per enrolled project/question, and in-flight jobs. Use the same ordering
  for the scan question projection and compaction; numeric managed serial
  breaks same-time ties. Old unpinned receipts may expire; old IDs cannot
  be reissued or replayed, and an expired uncertain scan can no longer be
  reconciled by its retired ID. Caller-assigned IDs remain untouched.
- `activity_coverage/4` uses half-open intersection, not observation-end
  pagination. Clip retained closed interval envelopes to the requested
  window, merge overlaps, separately report summed source duration and
  union duration overall and by source/explicit selected task. Include
  resolvable retained episode evidence (at most 256); count but exclude
  interrupted boundaries from totals. No open interval estimation, proof
  of work, completeness claim or inferred task. Recent deterministic
  consolidation adds `complete_interval_union_ms`; the legacy raw source
  duration remains unchanged. No new persistent copies of evidence.
- Three focused test declarations exercise coverage across actual SQLite
  restart and deletion, managed scan approval/recovery and retention.
- `scripts/sustained_workload.exs` drives 160 synthetic clock cycles with
  real SQLite, 320 reviewed read-only operations, resource revisions,
  source changes, change-feed rollover and restart. Reports host-measured
  cycle latency and DB/WAL bytes; verifies caps, pinned receipts, no replay
  and no active-resource resurrection. This is accelerated load with a
  fixture host, no inference or native capture; not a 24-hour soak test.
- No BEAM in the delivery environment. Runtime behavior, timing and new
  test pass counts are unverified until the host gates execute.

### WM-08 source delta

- Add `request_history_summary/4`, `history_summary/3` and
  `history_summaries/2,3`. Select two to six eligible retained historical
  records deterministically in a half-open observation timestamp range,
  within the existing 6,000-byte model input budget. Store frozen window,
  eligible-at-selection count and exact evidence identities in the same
  interpretation ledger. No recursive use of model prose as evidence.
- Require an explicitly configured local structured route and an idle
  background slot. Commit admission before returning a record; no volatile
  queue for explicit requests. Exact context deduplication, existing 60-second
  cooldown, timeout/cancellation and restart semantics. No automatic retry or
  periodic synthesis scheduler.
- Multi-record structured summary must cite the anchor plus at least one other
  valid distinct reference. Preserve original response validation and legacy
  context IDs. Retain optional hypotheses/questions as unverified commentary.
- Include latest accepted, uncorrected synthesis in project scope and local
  continuation alongside at most two ordinary interpretations. Independent
  summary lookup/list; no new fact assertions or cloud disclosure fields.
- Prune synthesis and dependent question answers/drafts on selected evidence
  expiry, revision invalidation or deletion; include resource-history changes
  in pruning. Reuse existing 256-record knowledge bound and single SQLite
  ledger. No new capability or tool grants.
- Three focused test declarations for deterministic selection/citation bounds,
  persistence/correction and mixed evidence invalidation. Add actual local
  synthetic history synthesis smoke and reusable portable qualification script.
  No BEAM in delivery environment, so compilation, tests and live smoke are
  not yet qualified. No Menu Nook or selected visual capture changes.

### WM-09 functional delta

- Add bounded schema-1 `history_schedules` (64 project rows) with explicit
  revision-checked opt-in, interval 1 minute to 24 hours, and lookback from
  interval length to 7 days. Configuration binds a selected qualified local
  structured route ID and model; startup does not infer route selection from
  the durable row. No model output enables scheduling.
- Evaluate only when running, project enrolled, matching route selected, and
  the existing background slot and ordinary attention queue are empty.
  Integrate with the existing timer, per-project/purpose cooldown, and worker.
  Collapse missed periods into one current rolling window; do not backfill.
- Advance next due time and evaluation watermark atomically with a running
  interpretation record before dispatch. Skip insufficient/unchanged evidence
  and retained prior attempts at the same selected evidence set. No automatic
  retries of a failed/interrupted/corrected interpretation on unchanged evidence.
  A selected record must be newly observed at or after the previous evaluation
  cutoff for later automatic inference. Late reports with older timestamps
  remain available for explicit synthesis, not automatic replay.
- Disabling/editing a schedule, changing routes, pause or evidence invalidation
  cancels scheduled workers through the current attention lifecycle. Restart
  interrupts running work; clear history and forget project remove schedules.
  Retained summary pointer is pruned with its underlying record; no new source
  reads, capabilities, DB, provider, or native host changes.
- Three focused declarations cover SQLite opt-in, restart, route/revision and
  pause/disable, and pure atomic cursor/recovery/deduplication. The updated
  actual local synthetic smoke checks scheduled admission, explicit exact-window
  deduplication, restart route suspension, unchanged-window skip and deletion.
  Source and archive checks only in delivery environment; host qualification pending.

### WM-10 selected visual boundary

- Inference 0.6.0 has a binary-text-only message contract. Its tagged
  Ollixir adapter forwards role and text, not image attachments; its public
  capability list does not advertise vision. Verified against tagged public
  source (`message.ex` and `adapters/ollixir.ex` under apps/inference/lib/inference).
  No Base64-in-text workaround, unreviewed direct runtime provider call,
  or change to the pinned inference dependency.
- Add host-reported PNG descriptor (SHA-256, media type, width, height, bytes;
  at most 2048 per dimension and 2 MiB). Only metadata enters the runtime.
  The host validates decoded dimensions, minimizes image content and presents
  the exact bytes to the operator. A pure byte-check helper binds the digest.
- One volatile preview per active source, 30-second monotonic expiry. Bind
  project, generation, material source state and sequence, frozen task
  context and current resource revision. A changed source even within a
  same-timestamp batch invalidates review; unchanged reports do not.
- Exact preview ID/digest confirmation consumes the preview and returns an
  inert receipt with `dispatchable: false`. No capture, inference, ledger
  persistence, image-derived questions or evidence association. Discard,
  replacement, pause, loss of freshness, context change and restart revoke
  previews. Future actual visual dispatch must require new review and a
  qualified image route, not reuse this receipt.
- Four focused scenarios cover descriptor validation, no durable mutation,
  one-shot review, source/batch/gap/expiry/task/resource changes and SQLite
  restart. The host qualifier verifies the actual pinned Inference text
  boundary and independently attempts two opposite synthetic PNG panels
  via the already-installed Ollixir consumer. No private file or desktop
  image, model pull, or cloud fallback. The optional direct vision outcome
  is recorded independently, not treated as Jarvis image-route qualification.
- New source needs host compilation/testing and packaging. No BEAM is
  available in delivery environment. Source and archive integrity checked.

### WM-11 cross-window continuity and question grouping

- Select at most two accepted, uncorrected summaries independently of the
  current interpretation page. Preserve the newest; choose the newest older
  distinct window whose summary cites at least one additional retained
  evidence ID. Do not recursively synthesize model prose or claim complete
  history. Supporting original evidence remains project-scoped and is
  deduplicated by ID. Corrections and evidence removal change the selection.
- `world_model/3` includes `continuity_summaries` and `question_groups`,
  without changing the existing latest-summary field or interpretation page.
  The existing three-interpretation limit remains: optionally two historical
  summaries and one recent interpretation. Keep the original single-window
  selection if the expanded local briefing exceeds the 16 KB optional budget;
  the final cognition request still enforces its existing 24 KB hard limit.
- Group only untouched open model questions with exactly matching text and
  sorted evidence IDs. Exclude edited, resolved, deferred, acquired or
  acquisition-planned questions. Group IDs are scoped presentation metadata,
  never actionable IDs. The original questions, revisions, individual user
  answers, read proposals and independent authority remain unchanged.
- Local briefing presents one representative with member IDs for identical
  questions, up to eight questions total. Add each selected question together
  with all original, resolution and acquired evidence IDs; skip a question
  if its complete support is unavailable or exceeds the optional budget.
  Never truncate a question's support or treat one member's answer as shared.
- Three focused test declarations cover SQLite restart and independent
  answers/corrections/deletion, conservative grouping, and optional context
  budget/reference closure. Existing real local and package gates are retained.
  Static inspection only in the delivery environment (no BEAM installed).

### WM-12 provenance-aware task resumption

- `Jarvis.task_resume/3` reads an exact enrolled project and task without
  selecting the task, changing intent, or issuing an acquisition. It uses
  retained task associations independent of the ordinary project page.
- Include current user task/goal, explicit plan and prerequisite state,
  complete support for evidence-linked progress, at most two recent closed
  episodes, three distinct associated resources and three open explicit
  user questions. Report retained counts and truncation. No inferred progress.
- Distinguish frozen task revision at observation and last reported resource
  revision from current user intent. Include only an excerpt acquired under
  the requested task, never transfer another task's excerpt into this packet.
  Revision advance, deletion and retention prune support through the existing
  ledger rules; recompute from originals, no new persistence or authority.
- The selected-task packet appears in `world_model/3` with resolvable original
  evidence, even when outside the normal project page. Local briefing adds
  the entire packet and its support atomically within the existing 16 KB
  optional budget before general questions. It may omit the packet under
  budget pressure. Existing 24 KB hard limit and local-only route unchanged.
- Three focused tests cover scope/pagination/revision, real SQLite restart
  and deletion, bounded packet and missing/oversized support. Existing live
  consumer and accelerated workload now verify the new packet and recovery;
  no new inference request or dependency is introduced.
- Portable qualifier formats the checked-in live consumer explicitly.
  New source and archive statically checked; compilation and runtime pending.

### WM-13 task-scoped question assistance

- `Jarvis.task_questions/3` returns an independent read-only inventory of
  at most three retained questions for an exact enrolled task. Open first,
  then deferred, then resolved; explicit user questions first within each
  status. Counts describe the entire retained inventory, not just the page.
- Include model questions only if all original citations carry the same
  frozen explicitly selected task. Mixed-task and unbound citations are
  not attributed. Task revision mismatch remains visible; correction and
  evidence expiry remove associated model questions. Answers remain user
  assertions, with original/answer citations retained.
- Include up to two saved current drafts, two historical-association read
  suggestions for explicit user questions, and two retained reviewed excerpts
  acquired under that task. Preserve exact question/resource revision and
  latest retained attempt status, distinguishing stale revisions. Receipts
  and current metadata support attempts; no excerpt from another task enters
  the task packet. No automatic resolution, approval or execution.
- Add the selected task's `task_questions` packet to the maintained project
  view and admit it independently of `task_resume` into bounded local recall.
  All referenced support enters together or the optional packet is omitted.
  No legacy cloud disclosure change, new dependency, storage or job type.
- Three focused test declarations cover exact drafts, receipt and excerpt
  expiry, explicit answers, SQLite restart, mixed-task citation rejection,
  corrections, independent scope and complete-support local briefing.
  The permanent live consumer reviews an actual synthetic file through a
  question-bound draft, and the accelerated workload uses 160 question-bound
  resource reads plus 160 scans. Both verify candidate evidence after restart.
  Static/archive checks only here; host execution remains pending.

### WM-14 advisory task continuation and guarded review

- `Jarvis.task_steps/3` builds up to six evidence-bound advisory next steps
  from task resumption and task questions. Unselected and blocked tasks
  expose selection or prerequisite/status review; ready tasks distinguish
  asking the user, considering current candidate evidence, saved-read
  review, and historical-association suggestions. The selected task view
  includes `task_steps` with all referenced support already in its evidence.
  Question/step truncation is explicit. No new cognition request or cloud
  disclosure field; these are deterministic host presentation surfaces.
- `Jarvis.prepare_task_step/5` (default operation ID `:auto`) accepts only a
  current saved-read step for the selected ready task. It reuses the exact
  existing reviewed read capability; no execution until confirmation.
  Preview binds a task guard (current explicit context and plan/prerequisite
  state) plus saved plan identity. Confirmation, dispatch and receipt
  admission revalidate; runtime transitions permanently mark invalidated
  guards stale even if a same-timestamp selection later returns. Explicit
  task-step authority never transfers to an ordinary advisory step.
  Other existing trusted read APIs retain their contracts. Pause and restart
  still invalidate previews. No model tool or implicit resolution.
- Three new behavioral fixtures cover exact review and blocking, same-clock
  selection round-trip and late-read rejection, restart and resource revision
  invalidation. The permanent live consumer uses a guarded saved read and
  verifies candidate evidence after restart. Accelerated workload now runs
  640 cycles (1280 reviewed operations), three intermediate restarts and one
  final restart, checks task step support and existing bounded retention.
  Simulated time is about 54 hours; actual wall-clock and native soak remain
  unqualified. The formatter gate now explicitly formats the app/core files
  before checking both formatter scopes. Static/archive checks only here.

## 4p. WM-15 functional delta

- Add `Jarvis.host_frame/2-3`, a trusted in-VM, atomic, project-scoped
  presentation poll over the existing cached default world model. The opaque
  token binds runtime consent session, project and semantic revision. The
  frame contains an as-of time, running/paused mode and storage status;
  `replace` carries one complete view, `unchanged` carries no repeated
  content, and `clear` carries no view or token. Invalid requests fail;
  callers must clear on errors, transport loss and scope switch. Pause,
  forgotten scope and storage failure cannot return cached private context;
  a pause/resume missed by the host and a process restart force replacement.
  Tokens are cache validators, not approval, security or delivery receipts.
- Three new tests exercise unrelated-project/heartbeat stability, scope
  isolation, citation completeness, pause/resume and SQLite restart. Extend
  the existing storage-failure fixture to assert explicit cache clearing.
  The permanent Ollixir consumer presents a saved read from the returned
  frame, confirms using the existing exact preview, and checks cache
  replacement and revocation after restart. No new authority.
- A separate real-clock smoke uses SQLite and the selected installed local
  Ollixir model, no clock injection or manual ticks. It waits for unattended
  source expiry and for two actual 60-second schedule periods. The first
  read after each wait must observe a completed autonomous timer transition;
  one summary must be accepted with original citations and the next period
  must skip unchanged evidence. Verify recovery and pause, record measured
  latency and episode bounds in `wall-clock/report.json`. Keep the existing
  640-cycle accelerated gate. This is a short wall-clock smoke, not a
  production multi-day soak; no native capture or image inference.

## 4q. WM-16 functional delta

- Add `Jarvis.Host.Presentation`, a serialized, volatile cache for an explicitly
  selected project and one local runtime PID. No process, timer, persistence,
  capture or automatic action is introduced. `open/3` starts empty; `poll/1`
  consumes the atomic frame; `current/1` returns the cached view and BEAM
  monotonic deadline only while fresh. Lease 100–10000 ms (default 2000),
  measured conservatively from poll start. Unchanged renews only an existing
  matching, still-fresh cache. Late polls, transport failure, pause, missing
  project and failed storage clear payload and token. Expired caches must be
  replaced, not renewed. `clear/1` revokes local scope; `select/2` explicitly
  selects and empties the cache. A dead PID never automatically rebinds to a
  replacement. A host must independently clear its display at lease expiry
  or local consent revocation; the adapter does not own a native renderer.
- `Jarvis.prepare_frame_step/6` (operation defaults to `:auto`) validates the
  current scoped frame token, selected task and displayed reviewable step in
  one runtime callback, then reuses the guarded saved-read preview path.
  It refreshes expiry and projection first. Stale tokens, another project's
  token, or a token from before pause/resume are rejected. An unchanged
  unrelated project does not revoke the frame. `Presentation.prepare/3`
  checks the lease and cached step before requesting the same preview.
  Neither token nor lease grants read permission; exact user confirmation,
  task/prerequisite guards, dispatch and receipt checks remain authoritative.
  A timed-out or expired prepare may leave an inert preview, never a read.
- Three new tests cover scope, lease, local clear, suspended runtime, pinned
  PID replacement, wrong scope and stale frame review. Extend the failing
  store test. The locked real local consumer prepares its reviewed synthetic
  acquisition through the presentation adapter and verifies pause clearing.
  Retain the 640-cycle workload and real-clock gates. Current execution
  pending; no dependency, ledger schema, model transport or native change.

## 5. Next iteration

Qualify WM-16. The portable host consumption contract is ready for actual
native integration once the separate host repository is supplied and that
phase is authorized. A production multi-day wall-clock soak remains separate
from the accelerated and two-period fixtures. Runtime visual inference still
requires an explicit upstream Inference image contract and a qualified
installed local vision model. Menu Nook remains out of scope for this ZIP.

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

### WM-06 host qualification

- Result: 53 passed, 1 excluded
- Release quality, real Git/SQLite, local cognition regression,
  Weld verification and Hex construction passed.
- Evidence: `/tmp/jarvis/wm06.Ul6m8ii9`.

### WM-07 host qualification

- Result: 56 passed, 1 excluded
- Real Git/SQLite, local cognition, Weld and Hex passed.
- Reviewed workload operations: 320.
- Workload elapsed: 8991 ms.
- Cycle p50: 58 ms.
- Cycle p95: 67 ms.
- Retained jobs: 130.
- Evidence: `/tmp/jarvis/wm07.amWsVRAL`.

### WM-08 citation admission repair (source)

- Initial host quality: 59 passed, 1 excluded; real Git: 3 passed.
- Accelerated workload: 320 operations, 9013 ms, p95 67 ms.
- Prior local episode/scan/resource loop passed. History synthesis failed
  strict citation admission; raw returned references were not retained.
- History requests now constrain complete citation groups using scalar enums
  (31 summary groups and 63 other groups at six records). Unknown, duplicate,
  noncanonical and insufficient references remain rejected. Normalized durable
  IDs and existing non-history model schemas remain unchanged.
- Correct the live smoke health match and add a targeted QC resume option.
  Repaired source and actual historical synthesis passed on the host (see
  final WM-08 qualification below).

### WM-08 final host qualification

- 59 passed, 1 excluded; real Git: 3 passed.
- Actual local historical synthesis accepted after citation repair.
- All portable qualification gates passed.
- Workload: 320 operations, 9013 ms, p95 67 ms.
- Retained jobs: 130.
- Weld and Hex passed; dependency locks unchanged.
- Evidence: /tmp/jarvis/wm08.mr5NihaF
- Native integration and long-duration soak remain pending.

### WM-09 host qualification

- Result: 62 passed, 1 excluded
- Real Git/SQLite, actual local cognition and periodic synthesis passed.
- Weld and Hex passed; dependency locks unchanged.
- Workload: 320 reviewed operations, 9187 ms, p95 69 ms, 130 retained jobs.
- Evidence: `/tmp/jarvis/wm09.voIBnnlo`.
- Accelerated fixture only; native and long-duration soak pending.

### WM-10 host qualification

- Result: 66 passed, 1 excluded
- Real Git/SQLite, local cognition and periodic synthesis passed.
- Weld and Hex passed; dependency locks unchanged.
- Workload: 320 operations, 9051 ms, p95 68 ms, 130 retained jobs.
- Actual pinned Inference rejects image content parts.
- Direct synthetic Ollixir probe: not_run_no_eligible_local_model.
- Model and digest: None, None.
- Runtime visual dispatch remains blocked, irrespective of probe outcome.
- Evidence: `/tmp/jarvis/wm10.YU3quZqd`.
- Native and long-duration soak pending.

### WM-11 qualification fixture recovery

- The original temporary live consumer was removed. Reconstructed its
  synthetic episode, scan, resource, citation, recall and restart checks
  as a versioned fixture under `scripts/live_consumer`.
- The old consumer lock could not be recovered. Seed the replacement
  from the unchanged application lock and add the documented Ollixir
  0.2.1 pin; retain the resulting consumer lock after locked resolution.
- This is a replacement live regression, not an assertion of identical
  transitive versions or byte-for-byte recovery. Host qualification pending.

### WM-11 citation repair

- Initial source qualification: 69 passed, 1 excluded; real Git: 3 passed.
- Accelerated workload: 320 operations, 9176 ms, p95 67 ms, 130 jobs retained.
- Replacement consumer lock resolved and verified. Actual local episode
  interpretation failed closed on invalid citations.
- Extend the previously qualified scalar citation-group schema to all
  interpretation purposes. Retain strict reference and anchor validation.
- Resume requires source requalification and the remaining live/package gates.

### WM-11 host qualification

- Result: 69 passed, 1 excluded
- Real Git/SQLite, local cognition and periodic synthesis passed.
- Distinct-window selection, independent question grouping and bounded briefing fixtures passed.
- Weld and Hex passed; application and maintainer dependency locks unchanged.
- Reconstructed live consumer passed with its separately retained lock.
- Workload: 320 operations, 9176 ms, p95 67 ms, 130 retained jobs.
- Actual pinned Inference rejects image content parts.
- Direct synthetic Ollixir probe: not_run_no_eligible_local_model.
- Model and digest: None, None.
- Runtime visual dispatch remains blocked, irrespective of probe outcome.
- Evidence: `/tmp/jarvis/wm11.7cUkidVs`.
- Native and long-duration soak pending.

### WM-12 host qualification

- Result: 72 passed, 1 excluded
- Real Git/SQLite, local cognition, periodic synthesis and task resumption passed.
- Task resumption retained original citations across SQLite restart.
- Weld and Hex passed; all four dependency locks unchanged.
- Workload: 320 operations, 9393 ms, p95 70 ms, 130 retained jobs.
- Workload task packet: 5 supporting records; 64 retained episodes.
- Direct synthetic Ollixir probe: not_run_no_eligible_local_model; runtime visual dispatch remains blocked.
- Evidence: `/tmp/jarvis/wm12.NdpOlbH7`.
- Native integration and long-duration soak pending.

### WM-13 host qualification

- Result: 75 passed, 1 excluded
- Real Git/SQLite, local cognition, periodic synthesis and task resumption passed.
- Task resumption and question assistance retained original citations across SQLite restart.
- Actual reviewed question-bound acquisition retained evidence without answering the question.
- Weld and Hex passed; all four dependency locks unchanged.
- Workload: 320 operations, 9712 ms, p95 72 ms, 130 retained jobs.
- Workload task packet: 6 supporting records; 64 retained episodes.
- Workload task question packet: 4 supporting records.
- Direct synthetic Ollixir probe: not_run_no_eligible_local_model; runtime visual dispatch remains blocked.
- Evidence: `/tmp/jarvis/wm13.Jh9nawbj`.
- Native integration and long-duration soak pending.

### WM-14 host qualification

- Result: 78 passed, 1 excluded
- Real Git/SQLite, local cognition, periodic synthesis and task resumption passed.
- Task resumption and question assistance retained original citations across SQLite restart.
- Actual saved-read task step required exact preview confirmation and retained candidate evidence without answering the question.
- Guarded preview and late-read revocation fixtures passed.
- Accelerated workload: 640 guarded reads, 3 intermediate restarts plus final restart; 193280000 ms simulated time.
- Weld and Hex passed; all four dependency locks unchanged.
- Workload: 1280 operations, 48360 ms, p95 84 ms, 130 retained jobs.
- Workload task packet: 6 supporting records; 64 retained episodes.
- Workload task question packet: 4 supporting records.
- Direct synthetic Ollixir probe: not_run_no_eligible_local_model; runtime visual dispatch remains blocked.
- Evidence: `/tmp/jarvis/wm14.dP8bzEzU`.
- Native integration and long-duration soak pending.

### WM-15 host qualification

- Result: 81 passed, 1 excluded
- Real Git/SQLite, local cognition, periodic synthesis and task resumption passed.
- Task resumption and question assistance retained original citations across SQLite restart.
- Actual saved-read task step required exact preview confirmation and retained candidate evidence without answering the question.
- Guarded preview and late-read revocation fixtures passed.
- Scoped host frame replacement, unchanged polling, pause, restart and cache revocation passed.
- Real-clock smoke: 126752 ms; episode 1102 ms; timer admission lag 1 ms; unchanged period lag 6 ms.
- Two actual minute periods, one accepted summary, no duplicate synthesis, one SQLite restart and zero manual ticks.
- Accelerated workload: 640 guarded reads, 3 intermediate restarts plus final restart; 193280000 ms simulated time.
- Weld and Hex passed; all four dependency locks unchanged.
- Workload: 1280 operations, 48873 ms, p95 85 ms, 130 retained jobs.
- Workload task packet: 6 supporting records; 64 retained episodes.
- Workload task question packet: 4 supporting records.
- Direct synthetic Ollixir probe: not_run_no_eligible_local_model; runtime visual dispatch remains blocked.
- Evidence: `/tmp/jarvis/wm15.5S4xoNx2`.
- Multi-day soak and native integration pending.

### WM-16 host qualification

- Result: 84 passed, 1 excluded
- Real Git/SQLite, local cognition, periodic synthesis and task resumption passed.
- Task resumption and question assistance retained original citations across SQLite restart.
- Actual saved-read task step required exact preview confirmation and retained candidate evidence without answering the question.
- Guarded preview and late-read revocation fixtures passed.
- Scoped host frame replacement, unchanged polling, pause, restart and cache revocation passed.
- Expiring presentation cache, pinned runtime PID, blocked-runtime and store failure clearing passed.
- Current-frame saved-read preview prepared through the independent local consumer; wrong-scope and stale-frame rejection tested.
- Real-clock smoke: 126743 ms; episode 1102 ms; timer admission lag 1 ms; unchanged period lag 3 ms.
- Two actual minute periods, one accepted summary, no duplicate synthesis, one SQLite restart and zero manual ticks.
- Accelerated workload: 640 guarded reads, 3 intermediate restarts plus final restart; 193280000 ms simulated time.
- Weld and Hex passed; all four dependency locks unchanged.
- Workload: 1280 operations, 49103 ms, p95 85 ms, 130 retained jobs.
- Workload task packet: 6 supporting records; 64 retained episodes.
- Workload task question packet: 4 supporting records.
- Direct synthetic Ollixir probe: not_run_no_eligible_local_model; runtime visual dispatch remains blocked.
- Evidence: `/tmp/jarvis/wm16.RB6x33Py`.
- Multi-day soak and native integration pending.
