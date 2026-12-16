<p align="center">
  <a href="apps/jarvis"><img src="apps/jarvis/assets/jarvis.svg" width="200" height="200" alt="Jarvis" /></a>
</p>
<p align="center">
  <a href="https://github.com/nshkrdotcom/jarvis"><img alt="GitHub" src="https://img.shields.io/badge/GitHub-jarvis-30363d?logo=github" /></a>
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-64748b" /></a>
</p>

# Jarvis

Jarvis is an Elixir library for keeping a record of work across sessions. A host can ask what changed, which observations support a conclusion and where a task left off. The host controls access to files and devices. Jarvis records evidence, checks permissions and keeps model interpretations separate from user corrections.

Start with the [library guide](apps/jarvis/README.md) to embed Jarvis or see [developer checks](#developer-checks) to work on this repository.

## How hosts use Jarvis

| Host | What it records | Where to start |
| --- | --- | --- |
| Paired Menu Nook desktop | A private journal of authorized streams, gaps, task revisions and supporting evidence | [Desktop guide](https://github.com/nshkrdotcom/menu-nook/tree/main/examples/desktop) |
| Standalone Elixir application | Project observations, checkpoints, reminders and reviewed operations | [Embed an instance](apps/jarvis/README.md#embed-an-instance) |
| Standalone host with checkout access | Git revisions, working changes and verification receipts | [Work memory](#longitudinal-work-memory-and-assistance) |

The desktop journal and standalone checkout store use different formats. Keep their profiles separate. Loading the library starts no profile, listener or model server.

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

The root Mix project runs workspace checks. [apps/jarvis](apps/jarvis) compiles four source components into one package.

- [Contracts](core/jarvis_contracts) define the observations and receipts a host can submit.
- [Core](core/jarvis_core) applies policy and derives project history.
- [Runtime](core/jarvis_runtime) manages profile ownership, storage and workers.
- [Cognition](core/jarvis_cognition) prepares model requests and checks replies.

Read the [world model guide](docs/WORLD_MODEL.md) for task planning, resource revisions, reviewed reads, coverage and historical summaries. The [implementation notes](docs/WORLD_MODEL_STATUS.md) track open work. The [host handoff](docs/HANDOFF.md) covers integration, and [qualification](docs/QUALIFICATION.md) describes separate live tests, including the local Hindsight trial.

Portable hosts can poll `Jarvis.host_frame/2-3` for an atomic scoped world
view and cache lifecycle. `Jarvis.Host.Presentation` provides a leased,
PID-bound cache and exact-frame saved-read review. See the host handoff
for when the host must clear the cache on revocation.

## Longitudinal work memory and assistance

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
invalidates access and pending answers. A standalone host can present questions,
answers, original evidence, corrections, resource timelines, and unresolved
investigation receipts.

See [Work memory](docs/WORK_MEMORY.md) for authority, storage limits and Windows qualification. A retained answer establishes what the model returned. Check the cited originals before relying on it.

## Paired desktop interpretation experiment

Activity Lab asks a narrower question. What can an observer conclude about a particular action from the events around it? A click may show an attempt. A matching response can provide evidence of the outcome.

Menu Nook supplies the timeline. `Jarvis.Core.ActivityLab` keeps measured and fictional events distinct, selects a bounded interval and checks each proposed claim against eligible citations. Missing coverage limits what the model can conclude. `Jarvis.Cognition.interpret_lab/3` checks the configured local Ollixir model and context budget before requesting a reply.

The experiment shares the profile's model capacity. It does not publish results to durable tasks or Hindsight. Menu Nook manages replay storage separately. See the [paired experiment](https://github.com/nshkrdotcom/menu-nook#paired-activity-lab-experiment) for capture and retention details. Live Windows and model checks require the exact revision in Menu Nook's `jarvis-pair.json`.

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

## License

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](LICENSE).
