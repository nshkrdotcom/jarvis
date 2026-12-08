# Jarvis — living world-model implementation status and handoff

**Iteration WM-02 · 2026-12-07 · portable Jarvis only · source candidate**

This is the handoff to maintain in the repository on every subsequent turn.
It tracks the complete world-model-first specification from the conversation,
not just the current patch. The full operating contract for implemented
behavior is in `docs/WORLD_MODEL.md`. Existing desktop integration details
remain in `docs/HANDOFF.md` as historical reference. This iteration does not
modify Menu Nook, install software, invoke real models, or publish anything.

## 1. Baseline and iteration protocol

- Intake: `jarvis-20261207-181842.zip`, clean checkout at
  `4a80fc128928e207747864d87053a703e9200a3e`, tree
  `e0a005eecf98bf0cbb8c257e07bce7458d0134c7`, 70 tracked files. This is the
  user-committed successor to the previously delivered `c1ad7fe` candidate.
- Source overlay preserves existing tracked files; no deletion entries.
  Preserve independent Git history, poncho layout, four portable components,
  root Blitz commands, staging/Weld, and dependency locks. The user commits.
- Qualification environment for next turn: user's Ubuntu 26.04 server via
  WAL, checkout `~/p/g/n/jarvis`, scratch/stage `/tmp/jarvis` or fresh child.
  The user executes long Bash blocks, commits and supplies subsequent ZIPs.
  Do not modify Menu Nook during the portable iteration series. Do not assume
  Ollama is installed on this host; check when actually qualifying. The user
  has Codex SDK access, but automatic desktop cognition stays local-only.
- Keep one authoritative runtime owner and SQLite ledger. No new OTP app,
  daemon, provider SDK dependency, graph database or unbounded agent loop.
- Every iteration update this file in place: replace current baseline and
  current evidence, update milestone table only for observed progress, record
  exact commands/counts and blockers, then choose the next smallest operating
  behavior. Preserve relevant decisions, not redundant old worklogs. Separate
  implemented source, executed qualification and future plans. Do not call a
  source candidate "done" because it contains test declarations.

## 2. Objective and full-scope status

The product loop is authorize observation -> admit evidence -> reduce state ->
maintain world model -> schedule relevant local interpretation -> reconcile
candidate knowledge -> retain useful records -> identify questions -> obtain
reviewed evidence -> reconcile -> recall/assist. Models interpret evidence;
verified facts and authorization remain deterministic. Elixir/OTP supplies
concurrency, supervision and recovery, not the knowledge semantics.

Legend: **S** = implemented in source, not necessarily compiled; **P** = partial
source or foundation only; **N** = not implemented; **Q** = qualification pending.
There are no newly qualified BEAM/SQLite/model paths this iteration.

| Scope from full specification | Status | What exists / remaining work |
| --- | --- | --- |
| 00 Baseline and toolchain | Q | User committed retained graph slice; locked setup, format, compile, full tests, SQLite and staged package still need actual execution. |
| 01 Continuous world model | S/Q | Default project views maintained at runtime callback boundary; stable semantic revisions, per-scope dirty keys, bounded change feed, freshness, deletion and restart reconstruction. Need tests and benchmark. |
| 02 Automatic local interpretation | S/Q | Explicit structured local route, material episode/scan triggers, supervised worker, cooldown/coalescing, durable records, validation, cancellation and historical recall. No startup backlog/retries; actual provider test pending. |
| 03 Questions and acquisition | P/Q | Deterministic scan gap with stable identity, reviewed acquisition bound to question, verified result and material history; statuses derived from durable jobs and evidence. Need actual Git executor qualification, richer persisted questions, model-generated candidate questions and optional scoped standing grants. No automatic scan. |
| 04 Goals and tasks | N | Explicit user goals/tasks, task lifecycle, active task boundaries, evidence-supported associations, progress and correction not implemented. Existing checkpoints and reminders remain. |
| 05 File-aware understanding | N | Host registry reference scanner exists; no resource/document observation contract, authorized content retrieval, file version identity or file/task knowledge. |
| 06 Visual context | N | No selected-window image source, temporary image lifecycle or multimodal completion. Separate consent required. |
| 07 Longitudinal personal agent | P | Durable coarse history and retained interpretations support bounded local recall. No larger historical queries, semantic consolidation across days, calibrated conflicts, goal reasoning, durable corrections or proactive notification policy. |
| Audio / other modalities | N | No transcription, browser/editor source, audio or cross-modal entity resolution. |
| Native integration / presentation | Q/deferred | Existing host stream, review and outbox APIs retained. No Menu Nook changes or Windows tests this turn; later expose change feed, background route selection, question/knowledge inspector and review. |
| Resource/security qualification | Q | Bounds and local-only policy in source; actual memory, CPU, latency, GPU, storage, host consent and OS access controls not measured. |

## 3. Implemented this iteration (actual source changes)

- `Jarvis.Runtime`: route opt-in, callback-driven reconciliation, semantic
  change cursor, scoped cache, and bounded attention using existing workers.
  Existing manual cognition/capability/review paths remain. Old automatic
  session reviews are declined while new background mode is selected so both
  paths do not run for the same purpose. No implicit host enablement.
- `WorldModel`, `World` and `Context`: semantic transition time separate from
  liveness, project graph views, retained interpretation evidence, latest
  scan question and bounded historical context. Current scan selected via its
  assertion, not an arbitrary newest history entry. New interpretations are
  explicitly labelled model interpretation, not verified assertions.
- `WorldModel.Knowledge` and `Ledger`: additive schema-1 fields
  `world_knowledge` (256 records globally) and `scan_history` (128 material
  scan observations globally). Commit running reservation before dispatch;
  settle accepted output atomically. Interrupted on restart; prune dependent
  interpretations on evidence deletion/eviction. Retire oldest terminal record
  when full. Automatic jobs do not consume the 4096 manual job slots. The
  existing aggregate store remains the only system of record.
- `WorldModel.Interpretation` and `Cognition.interpret/2`: structured local
  schema (`summary`, up to three `hypotheses`, each with short context-local
  refs). Validate and resolve references to real content IDs. Reject unexpected
  tools/extra fields/unresolvable citations. Treat all text as unverified;
  membership of citation IDs does not prove semantic correctness.
- `Assistance` and capability dispatcher: `prepare_world_scan/3` includes
  stable question identity in preview and job metadata. Confirm still uses
  existing policy, exact digest and host scanner. Current freshness resolves
  the gap; pending/running acquisition suppresses duplicate suggestions;
  failure/uncertain acquisition is deferred but may be reviewed again.
- Public APIs: `world_changes/1,2`, `world_status/1`,
  `configure_background/2`, `prepare_world_scan/3`; additions to version-1
  world view. No changes to native wire format. Require paused profile for
  `clear_history/2` to avoid deletion racing active evidence.
- `apps/jarvis/test/world_loop_test.exs`: four integrated scenarios, using
  ordinary ExUnit, deterministic clock, existing mock route and one SQLite
  restart. No separate testing framework. See section 5.

## 4. Current operating policy and intentional limitations

One background worker at a time; no start ahead of already-admitted manual
work. Queue 32, newest pending item per project/purpose, cooldown 60 seconds,
minimum episode one second, 60-second worker deadline. Episode admission
requires intact current source generation/sequence continuity. Drop invalid
queued work; suppress lock/pause/gap/disconnect/restart episode interpretation.
No automatic retry, no startup replay or backfill, no model-selected execution.
Pending work is volatile; running and terminal interpretation statuses durable.
Project scan history stores branch and counts, not file names or contents.
Repeated identical facts refresh current scan without triggering interpretation.
New knowledge does not recursively create new inference work. Existing explicit
local briefing includes up to three accepted interpretations plus evidence.

The aggregate and retention choices are deliberately small and revisable. On
cap, deterministic observation still works; older knowledge can be evicted.
No claim of complete historical recall. Material change feed is runtime-local,
not durable, and does not carry content. Freshness maintenance uses the existing
periodic tick and query-time expiry; measure cost before further optimization.
Interpretation candidates are only summaries/hypotheses; general question
lifecycle beyond scan status, semantic verification and user correction remain
future work. Scope is still explicit enrolled project and coarse activity, not
an inferred task/file or full digital twin. Models have no authority over tools.

## 5. Actual verification and blockers

Environment: Debian 13 Linux, no `elixir`, `erl`, `mix` or `ollama` on PATH.
DNS probes for Hex/Debian did not resolve. The user asked to qualify on their
Ubuntu server in the next turn; no dependency or toolchain installation was
performed here. No native host build or actual provider call was attempted.

- Input ZIP CRC verified, extracted checkout clean, HEAD/tree inspected.
- Git diff whitespace validation and source inventory performed; final ZIP
  verified against the staged source tree. No build products, `.git` or
  credentials included. Dependency locks unchanged. Exact archive hash is
  reported outside the source file to avoid self-referential metadata.
- Actual executable checks: `elixir --version`, `mix format --check-formatted`,
  and focused `mix test --project apps/jarvis -- test/world_loop_test.exs` each
  exited 127 (command not found). No test runner or compilation started.
- **ExUnit executed: 0.** Four new test declarations cover (1) autonomous
  material change feed and unchanged samples, (2) automatic accepted record,
  real SQLite restart, scope and deletion, (3) correlated reviewed scan and
  changed-vs-unchanged evidence with mock scanner/model, (4) invalid citation,
  disabling cognition and additive legacy normalization. These are test
  intentions, not observed passes. Existing tests retained.
- **Compilation and formatting unverified.** Expect ordinary `mix format`
  and recoverable compile/runtime fixes; inspect actual diagnostics. No claim
  of a working native, GPU or fully qualified product.

## 6. Next turn: lean Ubuntu qualification and then next buildout

Use the committed checkout, not a second hidden source base. First inspect
actual versions and working tree; verify Elixir 1.18+/OTP 27+ or review the
installed compatible configuration. Preserve the pinned dependency graph.
The core commands, to be assembled into the user's long Bash block later:

```sh
cd ~/p/g/n/jarvis
elixir --version
mix setup --locked
mix format
mix test --project apps/jarvis -- test/world_loop_test.exs test/world_model_test.exs
mix quality --release
```

Fix only observed failures; re-run the relevant tests then full quality. Check
actual SQLite driver execution from the test output. Then exercise the existing
real-checkout smoke with a trusted disposable private path; run the staged
Hex/Weld gate using a fresh external stage. No publishing. Keep the status doc
updated with actual command exit codes and test counts. Toolchain failure is a
blocker, not a reason to grow more unexecuted scaffolding.

For real local cognition, inspect `ollama list` and the host's actual local
endpoint later. Use a small temporary consuming Mix host under `/tmp/jarvis`
with the checked-out Jarvis app path, Exqlite and the existing recommended
`ollixir` 0.2.1 host dependency (verify actual compatible installed version).
A host-owned qualified route uses `Inference.Adapters.Ollixir`, installed model,
`http://127.0.0.1:11434`, `structured?: true`, `require_local` enforced by the
binding. Do not route private evidence through Codex to compensate for an
unavailable local model. Cloud Codex can be independently qualified using
explicit disclosure/preview and nonprivate fixture data only. Use existing
Git scanner example and coarse synthetic host activity for an isolated real
SQLite/Git/model product demonstration. Label synthetic activity honestly.
Measure model structured output/citation quality and resource use separately
from compilation and mock tests.

Once the portable loop qualifies, next substantive implementation target:
explicit user goals/tasks, selected task context with genuine activity boundary
association, and correction-aware task continuation. Extend frozen context and
retained evidence so a local interpretation can link an episode to a real task
rather than invent one. In parallel close remaining scan-question lifecycle
and real Git acceptance gaps. Only then add authorized logical resource IDs
and reviewed bounded resource acquisition. Do not build generic schema shells
with no runtime callers. Keep visual/audio/native changes deferred until
portable contracts and real behavior justify them.

## 7. Invariants for every subsequent change

1. World-model maintenance independent of prompts; no inference on unchanged
   heartbeat samples. Preserve meaningful semantic transition timing.
2. Distinguish observation, verified record, deterministic derivation,
   unverified interpretation and unknown. Evidence references remain scoped
   and resolvable; freshness is not certainty. No unsupported fact promotion.
3. One authoritative store/owner; atomically commit before claiming durable
   success. No raw input, credentials, private native paths or unbounded model
   context. Explicit profile/source/route/resource authority.
4. Local background cognition only, bounded and asynchronous. No retries that
   loop without new evidence. Unknown outcomes must not cause automatic effect
   replay. Model cannot grant permission or call arbitrary tools.
5. Revocation, deletion, stale binding and restart cannot resurrect invalid
   state. Evidence-dependent records are pruned. Logical deletion is not
   forensic erasure. Native consent remains independently controllable later.
6. Each milestone must have an actual running path and observed qualification.
   Preserve existing portable and package APIs unless a reviewed migration is
   required. Keep tests lean and behavioral, and differentiate simulated from
   real evidence. This file is the single living implementation status.
