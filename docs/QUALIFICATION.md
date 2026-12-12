# Qualification

**Current cross-repository source: D027 consolidated, through D031 recall repair.**

[WORK_MEMORY.md](WORK_MEMORY.md) documents the current connected work agent:
forward and reverse history, cold archive-v3, typed evidence investigation,
resource memory, local questions/citations/corrections, and verification.
The earlier portable WM status below is historical. D030 passed strict
core release quality (131 tests, one excluded), native build/signing, 47
host tests, actual committed/working interpretation, fixture-aware semantics,
and v3 restart/indexed recall. It stopped at local-model question validation
with `invalid_work_answer`; the fallback was correctly not accepted. D025
remains the last verified installed baseline. Apply the D031 repair overlays
on committed D030 Jarvis and D028 Menu Nook; do not reapply D026 or D027.
No separate setup or new grant is required for the existing enrolled profile.

On Windows, from the Menu Nook root, run `scripts/qualify-jarvis-product.ps1
-Install` after formatting/committing Jarvis and committing Menu Nook. It
retains the full previous gates and exercises new history, archive,
investigation and actual local-model recall paths. A private backup precedes
archive-v3 migration; never use an older executable on the migrated database.


WM-04 portable runtime, real Git/SQLite recovery, actual local cognition,
reviewed synthetic resource acquisition, Hex build and Weld verification
passed on the user host.

WM-05 passed focused tests, release quality, real Git/SQLite,
local cognition regression, Weld and Hex construction.

WM-06 extends portable task planning, evidence-linked progress and durable
acquisition suggestions. Portable host qualification passed. Run the complete
release suite; `task_planning_test.exs` adds three focused scenarios.

WM-07 adds managed reviewed scans, interval coverage and an accelerated
SQLite workload. Portable host qualification passed; prior WM-06 results are
retained. Run the full suite and the workload before claiming qualification.

WM-08 extends the local structured knowledge loop with explicit retained-window
synthesis, multi-record citations and independent summary lookup. Source
qualification passed. Three new focused scenarios are in
`history_summary_test.exs`; `scripts/history_summary_smoke.exs` exercises actual
Ollixir using synthetic resource revisions and SQLite restart/deletion.

WM-09 adds explicit periodic synthesis settings and a durable evaluation
cursor. WM-09 portable host qualification passed. `history_schedule_test.exs`
covers opt-in, SQLite restart, suspension and recovery/deduplication. The
history smoke now exercises scheduled admission using the existing actual
Ollixir route, explicit-window deduplication, restart and unchanged-evidence
skip. It must emit both `REAL_LOCAL_HISTORY_SUMMARY_VERIFIED` and
`REAL_LOCAL_PERIODIC_HISTORY_VERIFIED`.

Run the consolidated portable qualifier from the repository root:

    bash scripts/qualify_portable.sh

It runs release quality, the accelerated workload, real Git/SQLite, the
checked-in live consumer, actual history synthesis, Weld and a separate Hex
build. Logs are under /tmp/jarvis. Set JARVIS_LOCAL_MODEL to an installed
local model. The consumer in scripts/live_consumer uses the documented
Ollixir 0.2.1 pin. Its lock is bootstrapped once from the app lock,
verifying every app entry is unchanged, and retained in the repository.
Subsequent runs require that consumer lock; no old scratch directory is needed. This script does not commit, push or publish. If only history synthesis
failed and earlier gates passed, after applying a source repair use:

    bash scripts/qualify_portable.sh EXISTING_RUN --resume-history

This reruns release quality, retries history in a fresh profile, and finishes
Weld and Hex without repeating the previously passing fixture gates.

WM-10 adds four focused visual selection boundary tests. WM-10 portable host qualification passed. The same portable qualifier also verifies that
Inference's actual installed message contract rejects image parts. It tries
Ollixir on two generated images only, using an installed model advertising
vision; set JARVIS_VISION_MODEL to choose one explicitly. No model is pulled.
An unavailable or failed direct vision probe is reported in visual-report.json
and does not imply the portable runtime can handle images. No runtime visual
dispatch is enabled, regardless of the probe result. To rerun only the final
visual-boundary check after the earlier gates passed:

    bash scripts/qualify_portable.sh EXISTING_RUN --resume-visual

After every WM-10 portable gate passes, record measured results with:

    python3 scripts/record_wm10_qualification.py EXISTING_RUN

WM-11 extends cross-window continuation and conservative question grouping.
WM-11 portable host qualification passed. Three added scenarios in
`history_summary_test.exs` cover SQLite restart, independent question
resolution and correction, strict grouping, and complete-support briefing
admission. Run the existing portable qualifier. After it passes, record
measured results with:

    python3 scripts/record_wm11_qualification.py EXISTING_RUN

The pinned Inference visual block remains unchanged; no model is downloaded.

WM-12 adds three task resumption scenarios in `task_resumption_test.exs`.
WM-12 portable host qualification passed. The accelerated workload checks bounded
resumption after restart and includes task packet counts in report.json. The
permanent live consumer must emit `TASK_RESUMPTION_VERIFIED` along with its
existing world-loop marker. Run the portable qualifier and record the result:

    bash scripts/qualify_portable.sh EXISTING_RUN
    python3 scripts/record_wm12_qualification.py EXISTING_RUN

No dependency changes or vision model download. The live consumer remains
versioned, independent of old temporary directories.

WM-13 extends task question assistance with exact drafts, receipt/revision
status and cited task-scoped model questions. WM-13 portable host qualification passed.
The three new tests in `task_resumption_test.exs` cover lifecycle, scope and
support. The live consumer must emit `TASK_QUESTION_ASSISTANCE_VERIFIED`;
the workload retains 160 reviewed question-bound reads and 160 scans.
After the existing portable qualifier succeeds, record measured results:

    python3 scripts/record_wm13_qualification.py EXISTING_RUN

See WORLD_MODEL_STATUS.md for measured evidence and remaining scope.

WM-14 portable host qualification passed. The three new tests cover guarded
saved-read review, same-clock revocation and restart/revision invalidation.
The live consumer must emit `TASK_STEP_REVIEW_VERIFIED` and the extended
workload must emit `TASK_STEP_WORKLOAD_VERIFIED`. The qualifier explicitly
formats the app/core and scripts, then checks both formatter scopes.
Record measured results only after the full qualifier succeeds:

    python3 scripts/record_wm14_qualification.py EXISTING_RUN

## Regression checks

From the repository root:

    mix setup --locked
    mix format --check-formatted
    mix quality --release

For real Git/SQLite smoke, run from apps/jarvis with JARVIS_SMOKE_GIT,
JARVIS_SMOKE_CHECKOUT and a fresh JARVIS_SMOKE_PRIVATE_PARENT.

    mix test --warnings-as-errors --include live --include slow test/git_scan_test.exs

The synthetic local consumer is versioned under scripts/live_consumer.
The qualifier copies it to a fresh disposable directory and checks its lock.
The original scratch consumer is no longer required.
For the WM-11 citation repair, resume the existing run with
`bash scripts/qualify_portable.sh EXISTING_RUN --resume-local`.
This requalifies changed source and starts a fresh synthetic profile.

## Packaging

Follow the root README. Use independent fresh external stages for Weld
verification and Hex construction. Do not publish during qualification.

The maintainer uses Weld 0.20.4 and its pinned Hex Core 0.22.0.
No temporary dependency override is required.

Production Windows integration and long-duration/native workload qualification
remain pending; the WM-07 accelerated workload passed.

## Accelerated sustained-operation workload

From apps/jarvis, run against a fresh private output directory (the parent
must exist; the target must not exist):

    mix run ../../scripts/sustained_workload.exs /tmp/jarvis/fresh-workload

The synthetic host does not read any real project files or invoke models.
The WM-14 script runs 640 cycles, with 1280 reviewed operations and real SQLite
commits, three intermediate restarts and one final restart. It checks bounded
history/receipts, stale approval rejection, guarded saved-read task steps,
change-feed rollover and restart. Record report.json and the terminal
SUSTAINED_WORKLOAD_VERIFIED marker. Report measured latency and storage;
do not equate this accelerated fixture with a native or long-duration soak.


## WM-15 atomic presentation and real-clock smoke

WM-15 portable host qualification passed. The three new `host_frame_test.exs`
fixtures check complete scoped support, pause/restart cache revocation and
unrelated-project stability; the existing failing-store test checks clear
on persistence failure. The permanent live consumer must emit
`HOST_FRAME_VERIFIED`. The qualifier retains the 640-cycle accelerated
workload and adds `wall-clock` (two actual one-minute periods, one accepted
local summary, one unchanged-evidence evaluation, zero manual ticks,
source expiry and one SQLite restart). The gate runs in the locked consumer
with a fresh synthetic profile and a five-minute outer timeout. It neither
pulls models nor reads private resources. Record `wall-clock/report.json`
and `REAL_CLOCK_LOCAL_RUNTIME_VERIFIED` before recording the qualification.
If only that fixture requires repair, retain completed gates using
`bash scripts/qualify_portable.sh EXISTING_RUN --resume-wall-clock` before
fresh package staging. Do not use this resume for broader runtime changes.

    python3 scripts/record_wm15_qualification.py EXISTING_RUN

This short real-clock smoke is not a multi-day soak or native acceptance.


## WM-16 leased presentation and frame-scoped review

WM-16 portable host qualification passed. Two new `host_presentation_test.exs`
scenarios cover leases, scope selection, local clear, suspended runtime and
pinned PID death; one `task_resumption_test.exs` scenario covers stale and
wrong-scope frame review, unrelated-project stability, and ordinary consent.
The existing failing-store fixture checks cache clearing. The checked-in
local consumer uses the presentation cache and current-frame review, with
real SQLite and Ollixir. It must emit `HOST_PRESENTATION_VERIFIED` alongside
all existing markers. Keep the same accelerated workload, two-period
real-clock gate and independent package checks. After all gates pass:

    python3 scripts/record_wm16_qualification.py EXISTING_RUN

For a fixture-only local smoke repair, the existing `--resume-local` mode
rechecks source and retries the live and downstream gates. No actual native
renderer, multi-day soak or runtime vision dispatch is qualified by this run.
