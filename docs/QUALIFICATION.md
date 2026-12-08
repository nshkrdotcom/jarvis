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

Production Windows integration and sustained workload qualification
remain pending.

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
