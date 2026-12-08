# Qualification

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
previous live consumer, actual history synthesis, Weld and a separate Hex
build. Logs are under /tmp/jarvis. Set JARVIS_SMOKE_CONSUMER to the existing
synthetic consumer directory if it moved, and JARVIS_LOCAL_MODEL to an
installed local model. This script does not commit, push or publish. If only history synthesis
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

See WORLD_MODEL_STATUS.md for measured evidence and remaining scope.

## Regression checks

From the repository root:

    mix setup --locked
    mix format --check-formatted
    mix quality --release

For real Git/SQLite smoke, run from apps/jarvis with JARVIS_SMOKE_GIT,
JARVIS_SMOKE_CHECKOUT and a fresh JARVIS_SMOKE_PRIVATE_PARENT.

    mix test --warnings-as-errors --include real_checkout test/git_scan_test.exs

Reuse the qualified synthetic local consumer from:

    /tmp/jarvis/wm04.hxgtCXKG/consumer

Use fresh disposable fixture and profile directories.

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
The script runs 160 cycles, with 320 reviewed operations and real SQLite
commits, and checks bounded history/receipts, stale approval rejection,
change-feed rollover and restart. Record report.json and the terminal
SUSTAINED_WORKLOAD_VERIFIED marker. Report measured latency and storage;
do not equate this accelerated fixture with a native or long-duration soak.
