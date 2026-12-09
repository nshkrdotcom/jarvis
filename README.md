<p align="center">
  <a href="apps/jarvis"><img src="apps/jarvis/assets/jarvis.svg" width="200" height="200" alt="Jarvis" /></a>
</p>
<p align="center">
  <a href="https://github.com/nshkrdotcom/jarvis"><img alt="GitHub" src="https://img.shields.io/badge/GitHub-jarvis-30363d?logo=github" /></a>
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-64748b" /></a>
</p>

# Jarvis

A platform-independent cognitive runtime for Elixir applications. Jarvis keeps deterministic orchestration, world state and policy at its center, with local and cloud inference as optional cognitive services.

This repository uses a poncho layout: one public Mix library and reusable source components.

- [Jarvis library](apps/jarvis/README.md) — API, quick start and architecture.
- [World-model architecture and operating loop](docs/WORLD_MODEL.md) — continuous maintenance, local interpretation, explicit task context, reviewed question-driven acquisition, active resources, bounded revision history, task readiness, deliberate acquisition drafts, managed scan retention, clipped interval coverage, evidence-bound historical synthesis, opt-in periodic synthesis, distinct-window recall, presentation-only question grouping, provenance-aware task resumption, task-scoped question assistance, guarded advisory task steps and the inert selected visual boundary.
- [Living world-model status / next handoff](docs/WORLD_MODEL_STATUS.md) — scope coverage, actual evidence, pending work and iteration protocol.
- [Qualification and build status](docs/QUALIFICATION.md) — source verification and outstanding runtime checks.
- [Architecture and host integration handoff](docs/HANDOFF.md) — implementation status, boundaries and the path to Menu Nook integration.

Portable hosts can poll `Jarvis.host_frame/2-3` for an atomic scoped world
view and cache lifecycle. `Jarvis.Host.Presentation` provides a leased,
PID-bound cache and exact-frame saved-read review. See the host handoff
for clear-on-revocation rules;
this does not implement the separate native application.

## Developer checks

From the repository root, run `mix format` to format the workspace. Blitz runs
the application checks inside `apps/jarvis`, using that project's dependencies and build artifacts.

```sh
mix setup --locked
mix test
mix quality
```

`mix setup` fetches workspace, application, and maintainer dependencies. `mix test`
runs the Jarvis suite with warnings treated as errors. Test arguments go to the app,
for example `mix test --project apps/jarvis -- test/world_test.exs`. `mix quality`
checks formatting, compiles with warnings as errors, and runs the suite.
`mix quality --release` also compiles in production mode.

Weld verifies the self-contained package produced by the staging script. Give
Weld its own fresh stage outside the Git checkout. The stage starts with the
application lock; staged development dependencies resolve in that stage.
Give manual build/Hex and Weld separate fresh stages.

```sh
stage_dir="$(mktemp -d)/jarvis"
elixir scripts/stage_hex.exs "$stage_dir"
(
  cd tools/maintainer
  mix deps.get
  mix weld setup --root "$stage_dir"
  mix weld verify --artifact jarvis --root "$stage_dir"
)
```

### Independent checkout source

A trusted local host can configure the optional `checkout_source: "checkout"`
binding and authorize a list of enrolled projects with `configure_checkout/2`.
The runtime associates the binding with its configuring process. The host
submits ordered `checkout_commit`, `project_status` and `work_sample` evidence
without constructing synthetic desktop activity. `checkout_frontier/2` reports
the committed revision admitted durably with its evidence. The runtime queues
meaningful checkout evidence for its selected background route and recovers
eligible pending evidence on subsequent authorized operation. Legacy hosts
that do not configure this source keep their existing activity behavior.

---

## License

MIT — Copyright (c) 2026 nshkrdotcom. See [LICENSE](LICENSE).
