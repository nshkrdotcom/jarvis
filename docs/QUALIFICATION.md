# World-model first slice: qualification and handoff

**2026-12-07 | source candidate, not a qualified build**

## Intake and decisions

- Supplied `jarvis-20261207-174714.zip`, clean Git checkout at
  `b3b3d6fbecd624db57ab19f25a5e4dc1e0257a16` (tree
  `9708c6d8a18acee333bbffb0f2bd1c690194de9a`), 58 tracked baseline files.
- Preserve existing source component layout, application version, all three
  dependency locks, CI toolchain configuration, packaging and maintainer tools.
- Only Jarvis is changed. No native Menu Nook revision was supplied for this
  turn. No installation, push, publishing, GPU execution or capture occurred.
- Deliberate architecture decision: project-scoped read model on the existing
  ledger, not a second graph persistence engine. No raw observations are
  added. Inference remains optional and local-only for the new request.
- All baseline tracked files remain; no overlay deletion list entries.

## Actual checks and blockers

The environment is Debian Linux, x86-64. No Erlang, Elixir or Mix executables
were available. Dependency and toolchain retrieval was blocked by network/DNS
failures. The following commands were attempted:

| Command | Exit/status |
| --- | --- |
| ZIP CRC and safe extraction, Git HEAD/tree/status | Passed |
| `elixir --version` | 127: executable absent |
| `erl -version` | 127: executable absent |
| `mix setup --locked` | 127: executable absent |
| `mix format --check-formatted` | 127: executable absent |
| `mix test --project apps/jarvis -- test/world_model_test.exs` | 127: executable absent |
| `mix quality --release` | 127: executable absent |
| HTTPS reachability: GitHub, Hex, Debian | DNS failures (curl 6) or timeout (curl 28) |
| `git diff --check` | Passed; not equivalent to Elixir format |

Seven new ExUnit test declarations cover project scope, source expiry,
minimized deterministic evidence, bounded projection, graph reference
integrity, hypothesis isolation, reviewed scan proposal, local-only cognition,
changed context and SQLite restart/deletion. Zero ExUnit tests were executed.
Mock scanner and mock inference are test fixtures, not native or GPU results.
Compilation, formatter compliance, SQLite driver execution, actual local
completion and Windows integration remain unverified. Do not label the source
as fully compiled until the actual gates pass. Recover any narrow formatting,
compile or test errors before integrating. No new dependency is required.

## Run next

Use the repository CI toolchain (see `.github/workflows/ci.yml`) or the
supported Elixir 1.18+/OTP 27+ configuration. From the root of a fresh
extraction or clean overlay:

```sh
elixir --version
mix setup --locked
mix format --check-formatted
mix test --project apps/jarvis -- test/world_model_test.exs
mix quality --release
```

If formatting differs, run `mix format`, review the diff and rerun checks.
Do not change locks merely to make a check pass. With Elixir installed but
without dependencies, the pure contracts/core can also be compiled into a
fresh external directory on POSIX:

```sh
out=$(mktemp -d)
find core/jarvis_contracts/lib core/jarvis_core/lib -name '*.ex' -print0 \
  | xargs -0 elixirc --warnings-as-errors -o "$out"
```

This is only a pure-module check; full Mix compilation and tests remain
mandatory. Then stage to a fresh external path using the existing script and
qualify Hex/Weld as described in the root README. No package publishing.

For host qualification, keep Menu Nook's existing activity transport and
review/session behavior. Expose the new projection only on the authenticated
private console. Exercise an explicitly opted-in active sample, an idle or
expired transition, real registered read-only scan with prepare/confirm,
actual local-model briefing with named route, SQLite restart, and independent
pause. Compare resulting graph, evidence IDs, freshness, and receipt against
observed behavior. Measure baseline and updated CPU, RSS, query latency,
worker utilization and store writes before adding optimization or new sensors.
