<p align="center">
  <a href="apps/jarvis"><img src="apps/jarvis/assets/jarvis.svg" width="200" height="200" alt="Jarvis" /></a>
</p>
<p align="center">
  <a href="https://github.com/nshkrdotcom/jarvis"><img alt="GitHub" src="https://img.shields.io/badge/GitHub-jarvis-30363d?logo=github" /></a>
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-64748b" /></a>
</p>

# Jarvis

A platform-independent cognitive runtime for Elixir applications. Jarvis keeps deterministic orchestration, world state and policy at its center, with local and cloud inference as optional cognitive services.

## Long-term vision

The goal is to help you pick up a project months later and understand what you tried, why you made a decision, and which questions remain open. Jarvis should connect new discoveries to that earlier work and let you inspect the evidence behind each connection.

<p align="center">
  <img src="apps/jarvis/assets/world-model.svg" width="480" alt="Proposed personal world model linking goals, projects, people, resources, decisions, discoveries, and open questions over time." /><br />
  <em>Design goal for the personal world model. See <a href="docs/WORLD_MODEL_STATUS.md">current implementation status</a> for what works today.</em>
</p>

## Target cognitive architecture

The proposed runtime would let cooperating Elixir processes work at different speeds. Attention could flag a meaningful change immediately, while reflection could revisit it later in light of new evidence. A single runtime would own durable state and enforce permissions across those processes.

<p align="center">
  <img src="apps/jarvis/assets/cognitive-runtime.svg" width="800" alt="Proposed OTP runtime for observation, attention, interpretation, working memory, consolidation, recall, reflection and assistance. These functions share evidence, storage and inference under common authority controls." /><br />
  <em>Intended architecture. The division of responsibilities is a design goal still to be validated.</em>
</p>

### Design principles

- **Continuity** — Preserve the reasoning behind decisions so you can resume work months later.
- **Evidence** — Let you trace conclusions back to original observations.
- **Selective intelligence** — Use deterministic rules where they suffice and reserve costly inference for work that benefits from it.
- **Privacy** — Give you separate control over what Jarvis may observe, interpret, retain and disclose.
- **Learning** — Use corrections, discoveries and failed experiments to guide future assistance.

## Repository guide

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

## Longitudinal work memory and assistance

Jarvis maintains a private, evidence-linked history of authorized software
work. One runtime owns the durable revision, checkout authority, work
acquisition, investigation receipts, model workers and retained conclusions.
A cooperating host can supply verified checkout identity, a changed-resource
manifest, separate staged/unstaged observations, committed pages and executed
verification receipts. No synthetic activity, idle interval, pin or editor
selection is needed for checkout learning.

The independent forward frontier is complemented by a restart-safe reverse
cursor and repair of incomplete retained pages. Missing paths, withheld text,
rewritten history and explicit forgetting are different states. A bounded
investigation follows clipped evidence back to its exact authorized resource;
immutable commits or digest-revalidated working evidence are required. It
never accepts model-generated commands or paths.

The standalone checkout store creates archive-v3 and requires that exact
format on reopen. Earlier formats are refused without rewriting the file.
The paired Desktop journal has its own schema and admission protocol.
Retained originals are indexed independently of interpretations.
Exact frozen references are rehydrated on read. Complete,
settled historical groups move out of the bounded live ledger without losing
original IDs, records or ordering. Current and unresolved work remains hot.
Explicit forgetting removes both hot and cold records and prevents replay of
forgotten history. Older binaries must not open an archive-v3 profile.

The trusted local host API includes `Jarvis.memory_page/3`,
`Jarvis.work_evidence/3`, `Jarvis.work_threads/2`, `Jarvis.ask_work/3`,
`Jarvis.work_answer/3`, and `Jarvis.correct_work/4`, alongside the indexed
`Jarvis.history/5` API. Questions use bounded retained originals and the
configured local structured-output route. Answers cite actual originals,
including historical observations and user corrections, and distinguish
executed verification from inferred code behavior. A revoked scope or pause
invalidates access and pending answers. The product host presents questions,
answers, original evidence, corrections, resource timelines, and unresolved
investigation receipts.

See [Work memory](docs/WORK_MEMORY.md) for authority, persistence, retrieval,
limits and the integrated Windows qualification. This consolidated source
adds the full connected product path; actual runtime, model and Windows gates
must be established by the qualification run, not inferred from source.

---

## Paired desktop interpretation experiment

Source implementation for the active Activity Lab experiment is supplied in this
working tree, not yet qualified. `Jarvis.Core.ActivityLab` reduces committed
mouse motion, freezes bounded evidence and independently checks structured
proposals. `Jarvis.Cognition.interpret_lab/3` uses the configured pinned local
Ollixir route, checks its identity and advertised context ceiling, reserves the
response budget, and rejects unsupported or disclosure-bearing results. The
profile gate shares model capacity and the existing transient execution fence;
experimental requests are volatile and have no durable task or Hindsight output.
No actual keyboard feed is connected. The measured and fictional timelines have
independent identities. See Menu Nook's paired Activity Lab and the implementation
docset (0750–0753). Live Windows, model, privacy and quality qualification remains
open; update the Menu Nook pair pin to this exact committed revision before the
paired build.

## License

MIT — Copyright (c) 2026 nshkrdotcom. See [LICENSE](LICENSE).
