# Qualification

WM-04 portable runtime, real Git/SQLite recovery, actual local cognition,
reviewed synthetic resource acquisition, Hex build and Weld verification
passed on the user host.

WM-05 extends the qualified baseline but has not yet executed. Its four
new tests are in `apps/jarvis/test/resource_context_test.exs` and cover
resource observations, history, question-linked reads and managed retention.
Run them with warnings-as-errors and the full release suite after formatting.
Do not report a WM-05 pass until the host gates actually pass.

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
