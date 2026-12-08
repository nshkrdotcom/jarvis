# Jarvis — living world-model implementation status

**WM-04 | 2026-12-07 | portable Jarvis | source candidate**

Update this file in place each iteration. Scope is the full world-model
specification (`0001_the_big_design.md` in the user's brainstorms checkout).
This is the status authority, not a substitute for observed build evidence.
See [WORLD_MODEL.md](WORLD_MODEL.md) for implemented contracts and
[QUALIFICATION.md](QUALIFICATION.md) for the lean runbook. Menu Nook is out
of scope for this portable series.

## 1. Baseline and working process

- Input `jarvis-20261207-191943.zip`, clean user HEAD
  `e2f0fc6572cf5e5db665dbabf3641c070a9a3948`, tree
  `deee82d388cf8231ec33441127258b3962e2556c`, verified against checkout.
  WM-03 committed by user; its release compile stopped on one warning.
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
| 00 Baseline | Q WM-02; WM-04 pending | WM-02 green; WM-03 stopped on redundant clause; removed in WM-04. Current format/compile/tests pending. |
| 01 Continuous maintenance | Q WM-02; S extended | Maintained bounded views, scoped semantic revisions, change feed. WM-03 intent; WM-04 resource/question lifecycle participates. No measured sustained workload. |
| 02 Local interpretation | Q mock WM-02; S extended | Bounded auto episode/scan/excerpt cognition, immutable evidence contexts, durable reconciliation and correction. Actual local model rejected WM-02 output; WM-04 constrains refs, adds questions and sanitized diagnostics. Real response still needs qualification. |
| 03 Questions/acquisition | P/S | Existing reviewed scan; durable user questions; WM-04 model questions with explicit resolution/deferral/reopening and derived resource-revision gaps linked to reviewed reads. General cross-context question deduplication, model-to-capability mapping, standing grants and autonomous chained acquisition pending. |
| 04 Goals/tasks | S/P | WM-03 explicit goals/tasks/progress/selection, frozen episode attribution, correction, continuation and deletion. WM-04 freezes selected task at resource dispatch. Inferred task association, verified progress, dependencies/planning absent. |
| 05 File-aware understanding | S/P | WM-04 opaque host resource registry, monotonic revisions, exact reviewed 2 KiB excerpt read, receipt, graph/evidence and local interpretation, revision invalidation. Host adapter must implement private path resolution, access/revision verification and selected content policy. No general filesystem read, automatic discovery, editor transport, active-file observation or resource history beyond latest revision. |
| 06 Visual context | N | Separately consented selected visual context, temporary image lifecycle, multimodal adapter/route, evidence association pending. |
| 07 Longitudinal agent | P | Bounded activity, scans, retained interpretations, goals/tasks/questions/corrections, resource excerpts and continuation. Historical query ranges, consolidation, useful proactive assistance and sustainable operation retention pending. |
| Other modalities | N | Editor/browser/audio and cross-modal identity unresolved. |
| Native presentation | Deferred | No Nook changes. Windows transport/consent, real UI/tray and release acceptance remain unqualified. |
| Performance/privacy | P | Bounded state and local route policy; actual CPU/RAM/VRAM, long-running retention, backend containment and OS controls pending. |
| Package | Q partial; S fix pending | WM-02 fresh stage compile/tests/Hex build passed; Weld inventory missing mix.lock. WM-03 preserved lock in staging config; retest deferred by compiler warning. |
| Maintainer dependency | Open | Weld 0.20.3 requires hex_core ~>0.21.1. 0.21.1 reports two HIGH advisories; host resolver offers 0.22.0 outside range. No compatible remediation resolved. |

## 3. WM-04 functional delta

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
  This is a candidate improvement, not a proven fix of real Ollixir failure.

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

## 5. Next iteration

1. Qualify source on user host with `mix setup --locked`, `mix format`,
   `mix quality --release`. Fix real diagnostics without dropping flags.
2. Reuse the previous synthetic local consumer to establish actual local
   structured interpretation, not just backend readiness. If failure remains,
   inspect bounded synthetic response using `Interpretation.prompt/1`,
   `model_input/1`, `schema/1`, `reconcile/2`; do not log private data.
3. Separate fresh stage for Weld verification; keep package and dependency
   review separate. Retain exact evidence in this file. See runbook.
4. Next functional slice after qualification: semantic active resource
   observations and explicit task associations; bounded material resource
   history, reviewed acquisition linked to useful task gaps, historical
   continuation/consolidation, sustainable job retention. Model-question
   resolution through new verified evidence remains pending. Only later
   introduce selected visual context and real host-specific integration.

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
