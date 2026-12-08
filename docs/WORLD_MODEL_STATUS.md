# Jarvis — living world-model implementation status

**WM-03 | 2026-12-07 | portable Jarvis only | source candidate**

Maintain this file in place every iteration. It tracks the full world-model
specification in the user's `0001_the_big_design.md`, not just the latest diff.
The implemented contracts are in [WORLD_MODEL.md](WORLD_MODEL.md); historical
native integration guidance is in [HANDOFF.md](HANDOFF.md). No Menu Nook work
in the current portable series.

## 1. Baseline and iteration process

- Input `jarvis-20261207-184900.zip`: clean HEAD
  `362d5afa85669efec538f52708e970df825f76b4`, tree
  `2dc66de5d3baba23f4f6ce055503780ec87fb715`. This is the user-committed WM-02
  implementation, verified against the supplied checkout. The user runs all
  commands and commits; deliver clean tracked-source overlays, no deletions
  this pass. Retain the separate repository and poncho source layout.
- Working repository `~/p/g/n/jarvis`; disposable scratch `/tmp/jarvis`.
  User's actual qualification reported WSL2 Linux, Elixir 1.20.5 / OTP 29,
  Mix 1.20.5, Git 2.53.0. CI declares OTP 29.1.2 / Elixir 1.20.5; preserve
  the existing `~> 1.18` app declaration and do not pretend OTP 27 was run.
- One runtime owner, one store, existing supervised workers, no new SDK or
  database. Background cognition remains explicitly enabled local-only.
  Explicit Codex completion qualification is separate and uses nonprivate
  fixtures; do not fall back to cloud with private work evidence.
- On each turn: identify baseline, qualify actual changed behavior, update
  current evidence and milestone statuses, record exact failures separately
  from hypotheses, select next vertical slice. No extra handoff tree needed.

## 2. Full scope ledger

Legend: **Q** = qualified by observed execution; **S** = source implemented,
current revision needs execution; **P** = partial; **N** = not implemented.
Prior qualification does not automatically certify modified source.

| Full-design scope | Status | Current behavior / remaining work |
| --- | --- | --- |
| 00 Baseline | Q at WM-02 / WM-03 pending | Locked build and real Git/SQLite pass on actual host. WM-03 changes need format, compile and tests. |
| 01 Continuous maintenance | Q at WM-02 / S extended | Runtime materializes bounded views, semantic revisions and change feed. WM-03 adds scoped intentional state and task selection changes. No performance measurements yet. |
| 02 Local interpretation | Q mock at WM-02 / S extended | Automatic structured episode/scan interpretation, bounded attention, atomic reconciliation, retained knowledge. WM-03 frozen user task context and correction-aware recall. Real Ollixir test failed; diagnosis pending. |
| 03 Questions/acquisition | P | Stable scan question and reviewed correlated acquisition; real Git and SQLite separately qualified. WM-03 durable explicit user questions with lifecycle; model-generated questions, generic acquisition planning and standing grants not implemented. |
| 04 Goals/tasks | S/P | Explicit goals and tasks, optimistic revisions, statuses and user progress; selection cuts activity boundaries, frozen task/goal snapshots, task relations, continuation, durable corrections and targeted forgetting. No inferred task association, automated progress verification, dependencies or goal planning. |
| 05 File-aware understanding | N | Reference project scan only. Need opaque authorized resource IDs, semantic source, reviewed bounded content acquisition, resource revisions and evidence reconciliation. |
| 06 Visual context | N | Need separately consented selected visual inputs, local multimodal route, bounded temporary image lifecycle and evidence association. |
| 07 Longitudinal agent | P | Retained episodes, scans, interpretations, checkpoints, explicit goals/tasks/questions/corrections and continuation. Need larger time-range retrieval, durable consolidation, useful proactive assistance and sustainable storage maintenance. |
| Other modalities | N | Editor/browser integration, audio and cross-modal identity not implemented. |
| Native presentation | Deferred | Existing source stream API retained. Windows release, native consent, UI, tray and actual end-to-end host acceptance remain pending. |
| Resources/privacy | P/Q pending | Bounded queues/history and typed local routes; actual CPU, RAM, GPU model performance, retention, native OS controls and backend isolation not qualified. |
| Packaging | Q partial / S fix | Fresh staged source build, tests and Hex archive passed; Weld inventory failed on mix.lock. Candidate staging fix this turn. |
| Maintainer dependencies | Open | Two high advisories in hex_core 0.21.1; isolated update attempt failed. Do not invent new lock entries or assert remediation. |

## 3. WM-03 functional delta

- New pure `WorldModel.Intent` owns additive schema-1 `intent` collections:
  128 goals, 256 tasks, 128 questions, 128 corrections across the profile;
  selected task per project. IDs opaque, project references validated, text
  <=512 bytes, exact command fields, optimistic revision checks. Edits are
  explicit user assertions, not verification; no-op edits are idempotent.
- Trusted API: `intent/2`, `create_goal/4`, `revise_goal/5`, `create_task/4,5`,
  `revise_task/5`, `select_task/3`, `create_question/4,5`, `revise_question/5`,
  `correct_interpretation/4`, `revise_correction/5`, `forget_intent/4`.
  Use JSON string keys for revision fields. See WORLD_MODEL.md for examples.
- Selection is durable declared context, never live observation or proof of
  actual work. Changing/clearing selected task or editing its task/goal
  revision atomically closes existing project activity at the last admitted
  sample (`task_changed`), retains the previous frozen task/goal snapshot,
  and requires a fresh activity sample before opening a new interval. The
  project-level review session remains independent of task segmentation.
  Closing or deferring a selected task clears selection. Recovery preserves
  the declaration but requires fresh source binding for live observation.
- Episodes and crash markers carry `task_context` only when explicitly
  selected. Existing episode IDs, legacy row shape and model evidence digests
  without task context are preserved. `Knowledge` validates the new snapshot
  in its original context; ordinary qualifying task boundaries enter the
  same automatic local interpretation scheduler. No new model tools.
- World views include bounded intentional state, user-asserted evidence,
  task/goal/question relationships, and the selected-task assertion; `recall`
  includes `continuation` with selected context, recent tasks and open
  explicit questions. Task identity gap is omitted when user selection exists;
  file identity remains unknown. Scope keys group intentional records by
  project. Explicit local `brief_world` receives relevant bounded intent
  evidence, not all records. Legacy `brief_project` disclosure field
  `last_episode` strips new task text; no implicit expansion of cloud data.
- Correcting a retained accepted interpretation stores explicit user text
  alongside original immutable record. Projection marks old commentary
  `superseded`, excludes it from model recall, and exposes user correction
  evidence. Correction revisions are supported; no rewrite of original facts.
- Pause required for targeted forgetting. Delete dependent questions before
  tasks, deselect before deleting selected task, delete tasks before goals.
  Task forgetting removes frozen task context from retained episodes/markers;
  original evidence identities change, dependent interpretations and their
  corrections are pruned. `clear_history` preserves independent user intent;
  `forget_project` removes it. Logical deletion is not forensic erasure.
- Staging now copies the app's existing lock as the seed and declares
  `mix.lock` in Weld preserve inventory. Staged dev-only ExDoc still requires
  resolution; no tracked lock changed. Use independent fresh directories for
  manual Hex build and Weld verification. This is a candidate fix, not a
  successful Weld execution. No new runtime/provider dependency.
- Two additional integrated ExUnit scenarios in existing `world_loop_test.exs`
  cover task boundary splitting, SQLite restart, scoped questions and
  deletion; and automatic task-context interpretation, correction,
  context invalidation and dependent knowledge pruning. Existing tests remain.

## 4. Actual evidence carried forward from user terminal

### WM-02 on commit 362d5af (passed)

| Command | Observed |
| --- | --- |
| `mix setup --locked` | Pass; maintainer advisories reported |
| `mix format` / `git diff --check` | Pass, no tracked diff |
| `cd apps/jarvis; mix compile --warnings-as-errors` | Pass |
| `mix test --warnings-as-errors test/world_model_test.exs test/world_loop_test.exs` | 11 passed |
| `mix quality --release` | 43 passed, 1 excluded; dev/prod compile pass |
| `mix test --warnings-as-errors --include real_checkout test/git_scan_test.exs` | 3 passed, 10.3 s; real Git and SQLite restart smoke |
| `git diff --exit-code -- mix.lock apps/jarvis/mix.lock tools/maintainer/mix.lock` | Pass |

Qualification run `/tmp/jarvis/wm02.IzYMxMhL`; user output ends with clean
working tree and `QUALIFICATION PASSED`. Mock model tests are not real GPU
evidence. The actual checkout test is real Git/SQLite, not native capture.

### Follow-up WM-02-R (partial)

Run `/tmp/jarvis/wm02-real.C02X7FOr` on same commit, no source changes:

- Fresh staged source: compiled 34 Jarvis files, 43 tests passed/1 excluded,
  production compile passed, `mix hex.build` succeeded for jarvis 0.1.0.
  Package checksum `d2b7197048a3b6bd2799eea68147982f36ec474a6635abf8b1398fe91cd50cc4`.
  `mix weld setup` succeeded, `mix weld verify --artifact jarvis` failed with
  `operation_failed: source inventory missing mix.lock` (exit 3). Previous
  shell combined manual build and Weld despite root README recommending
  separate stages; correct both inventory declaration and procedure.
- Ollama 0.33.1 loopback responded. Installed models listed:
  `esc-qwen3:14b-nothink`, `qwen3:14b`,
  `hf.co/Qwen/Qwen3-14B-GGUF:Q4_K_M`. User selected first; `ollama show` reports
  14.8B Q4_K_M, 8192 configured context, 1024 generation limit. RTX 5060 Ti
  16311 MiB total, 4577 MiB used before model load. These are connectivity,
  configuration and hardware evidence, not actual inference success.
- `local-world-loop: FAIL (1)`, `maintainer-dependencies: FAIL (1)`; the user
  provided summary only, no failure text. Do not diagnose provider/solver
  root cause from exit code. Logs exist on user's host, not in source ZIP.
- Maintainer locked hex_core 0.21.1 reported HIGH advisories
  EEF-CVE-2026-141137 / CVE-2026-141137 and EEF-CVE-2026-141265 /
  CVE-2026-141265. Review the actual update solver output; Weld 0.20.3 declares
  `~> 0.21.1` in its existing lock metadata. Update maintainer graph in a
  separate reviewed step if a fixed compatible release exists. No auth flows
  or publish operation required for qualification.

### WM-03 in delivery environment

Source-only modifications; no Erlang/Elixir/Mix executable available. No
actual compilation, formatting, ExUnit, live model, package or Windows tests
were performed here. Source inventory, ZIP CRC, exact byte verification and
Git whitespace checks are the available checks; no claim of a green WM-03
build. Two new tests added (expected count if all baseline tests remain is
45 passing plus one excluded by default; actual count to be recorded).

## 5. Next qualification (one lean cycle)

First retrieve actual diagnostic tails from the previous run, without
printing private model prompts or credentials:

```sh
RUN=/tmp/jarvis/wm02-real.C02X7FOr
tail -n 65 "$RUN/local-world-loop.log"
tail -n 45 "$RUN/maintainer-dependencies.log"
```

After user commits this overlay, qualify the changed source from repo root:

```sh
cd ~/p/g/n/jarvis
mix setup --locked
mix format
git diff --check
mix test --project apps/jarvis -- test/world_loop_test.exs test/world_model_test.exs
mix quality --release
```

Use actual error output for targeted corrections. Run existing real checkout
smoke only as appropriate after the relevant changes. For staged package
verification, use two fresh external destinations (manual and Weld). Resolve
stage's ExDoc dependencies in its own lock; preserve app lock seed, never
publish. Use root README's Weld procedure. When real Ollixir failure is known,
fix the actual integration/consumer issue and repeat one real local model
loop; no duplicate synthetic harness. Do not treat an installed local model
as proved inference. Use actual local route, nonprivate fixture, actual
SQLite, real Git; synthetic coarse host observations honestly labelled.

## 6. Next substantive slice

Once WM-03 is qualified, complete the agent's purposeful question/acquisition
loop with model-generated bounded evidence-linked questions, stable identities,
resolution and review. Retain existing deterministic scan acquisition; add a
narrow scoped read-only grant only with explicit user authorization. Then add
portable semantic resource identity and an actual reviewed read-only resource
adapter using authorized synthetic/local test resources. Extend task-aware
recall to historical transitions and useful consolidation. Do not add generic
shell execution, raw capture, unbounded filesystem discovery, unrestricted
screenshots, ambient audio or remote inference fallback. Model readiness,
performance and actual native integration remain separate gates. Prefer one
integrated useful scenario per new behavior over excessive harnesses.

## 7. Invariants

World knowledge maintained independently of user prompts; no automatic
inference on unchanged observations; user assertions, verified evidence and
unverified model interpretation remain distinct. Stable scope and evidence
references, conservative temporal semantics, immutable historical attribution.
One authoritative durable store; commit before durable success. Explicit
consent/authority; local-only bounded background cognition; no arbitrary model
tools. Revocation, deletion, expiry and restart cannot resurrect invalid
knowledge. Effects have correlated receipts. Preserve portable APIs, native
independent pause and dependency locks unless a reviewed change is justified.
Each increment must have real callers, behavior and observed qualification.
