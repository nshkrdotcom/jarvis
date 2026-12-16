<p align="center">
  <a href="https://github.com/nshkrdotcom/jarvis"><img src="assets/jarvis.svg" width="200" height="200" alt="Jarvis" /></a>
</p>
<p align="center">
  <a href="https://hex.pm/packages/jarvis"><img alt="Hex" src="https://img.shields.io/hexpm/v/jarvis?color=64748b" /></a>
  <a href="https://hexdocs.pm/jarvis"><img alt="HexDocs" src="https://img.shields.io/badge/HexDocs-jarvis-64748b" /></a>
  <a href="https://github.com/nshkrdotcom/jarvis"><img alt="GitHub" src="https://img.shields.io/badge/GitHub-jarvis-30363d?logo=github" /></a>
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-64748b" /></a>
</p>

# Jarvis

Embed Jarvis in an Elixir application to track project changes, resume tasks and keep the evidence behind a briefing. Your application authenticates users, resolves paths and presents decisions for review. Jarvis checks each request against the permissions you supply. A model can suggest an action. Only the host can authorize it.

Choose the interface that matches your storage needs.

- **Standalone runtime.** Pass a keyword list to `Jarvis.start_link/1`. [Start an instance](#embed-an-instance), connect a source, then [observe and recall](#observe-and-recall). The examples below use this interface.
- **Paired journal.** Pass a profile map with an `:owner` to start `Jarvis.ProfileGate`. Menu Nook supplies the private profile, host identity and native session. The journal has its own database and admission protocol.

## Journal integration

The host registers with `register_host/5` and delegates a specific stream with `delegate_source/5`. Its reader opens the source, reserves a page and starts the read with `open_source/2`, `reserve_page/3` and `begin_read/2`. For retained evidence, `admit/6` binds the page to its sequence and cursor transition. Live observations use `observe_live/4`.

Use `current_work/2` and `timeline/3` to inspect a scope. `resume_task/5` accepts both an admission cut and a time limit so a later discovery need not appear in an earlier review. `correct_task/5` checks the expected revision. See the [profile tests](https://github.com/nshkrdotcom/jarvis/blob/main/apps/jarvis/test/profile_gate_test.exs) for host setup and failure cases.

## Architecture

The standalone runtime has one state owner per profile.

```text
Trusted host (e.g. NookDesktop)
  native transport / user authorization / private registry / UI
                       |
                       v
  Jarvis public facade and canonical contracts
                       |
        +--------------+---------------+
        |                              |
   Runtime state owner            Task.Supervisor
   World / policy / ledger        bounded external work
        |                              |
        |                     host scanner / Inference
        |
   Store.Memory or Store.SQLite
   durable jobs / receipts / reminders / outbox
```

| Source component | Responsibility |
| --- | --- |
| `jarvis_contracts` | Canonical events, capability catalog, host contracts |
| `jarvis_core` | Pure world, ledger, policy and workflow functions |
| `jarvis_runtime` | Instance lifecycle, persistence, timers, authorization, dispatch |
| `jarvis_cognition` | Context compilation, route restrictions and completion binding |

The root-level `core/` components compile into one `:jarvis` Mix application.
They are not separately published OTP apps. No Phoenix, Windows SDK, or native
wire protocol is part of Jarvis. `inference` is pinned to 0.6.2. The
SQLite adapter uses Exqlite 0.44.0. Provider SDKs are installed by the consuming
host. There is no automatic profile, network listener, or model server startup.

## Development

Use Elixir 1.18+ and OTP 27+. From the repository root, run the workspace aliases.

```sh
mix setup --locked
mix format
mix quality --release
```

For an interactive shell, run `iex -S mix` from `apps/jarvis`. Blitz runs workspace checks and Weld verifies the staged package. To use a local checkout in another application, add this dependency.

```elixir
{:jarvis, path: "../jarvis/apps/jarvis"}
```

A Git dependency must use a full checkout and `subdir: "apps/jarvis"`; do not
use sparse checkout because the source paths refer to sibling core components.
Use a pinned Git revision or a staged/published package for reproducible builds.

## Embed an instance

```elixir
children = [
  {Jarvis,
   name: MyHost.Jarvis,
   profile: "desktop",
   sources: ["desktop"],
   projects: ["menu-nook"],
   store: {Jarvis.Store.SQLite, private_profile_db_path}}
]
```

`private_profile_db_path` is an absolute host-selected path outside the source
checkout. Jarvis already declares Exqlite as a dependency.
The default `Jarvis.Store.Memory` is intentionally volatile, useful for tests.
If the selected store cannot load or commit, do not silently fall back to memory.

The host starts one instance per profile and supplies its enrollment. It owns
user consent and authentication. The facade is for trusted Elixir code; it is
not a wire endpoint or an OS security sandbox.

## Observe and recall

```elixir
alias Jarvis.Host.Activity

{:ok, jarvis} = Jarvis.start_link(
  sources: ["desktop"], projects: ["menu-nook"]
)
{:ok, generation} = Jarvis.connect_source(jarvis, "desktop")
{:ok, batch} = Activity.seed(
  "desktop", generation, :active, "menu-nook", true
)
:ok = Jarvis.ingest_batch(jarvis, batch)
{:ok, briefing_facts} = Jarvis.recall(jarvis, "menu-nook")
```

The host supplies an explicit project pin, session state and coarse engaged
boolean. Pinning is not evidence of work. Activity, lock, heartbeat loss,
disconnect and gaps govern focus intervals. Runtime-issued generations are
never reused across a reconnect. No raw input, window titles, clipboard contents,
paths or process identities cross this observation contract.

For a real read-only Git scan, configure a host `Jarvis.Host.Executor` with a
private project catalog. See [the reference scanner](examples/git_scan.exs).
`Jarvis.scan/3` is an explicitly initiated host operation, not a shell API.

## Project world model

The versioned, continuously maintained world model builds on the existing deterministic source
state and atomic ledger; it does not create a second database. `world_model/2,3`
returns a project-scoped graph of entities, evidence-linked assertions,
relations, retained episode/session references, reminder/receipt references,
unknowns and inert suggestions. It is a trusted host API. `limit` (default 16,
range 1–32) bounds each history collection; `truncated` describes omissions.
A source expiry or pause cannot be interpreted as continuing live focus.

```elixir
{:ok, view} = Jarvis.world_model(jarvis, "menu-nook", limit: 16)
Jarvis.Core.WorldModel.Query.timeline(view)
```

Records distinguish recorded, observed, derived and unknown state; the model
never infers task/file identity from coarse input. Evidence IDs are content
references within a returned projection, not authorization. The projection
omits raw input, source generations and paths. It includes enrolled resource
labels, reviewed excerpts and explicit user context. The host
must protect this private view and discard cached views on deletion or scope
change.

`Jarvis.world_changes/1,2` returns a bounded cursor/epoch change feed and
project semantic revisions. `Jarvis.world_status/1` shows background attention.
Automatic local interpretation is off by default. Configure a named structured
local route at startup with `background_route: route.id`, or explicitly select it
with `Jarvis.configure_background/2`. Pass `nil` to disable/cancel background work.
New qualifying activity closures and material scans can trigger bounded local
interpretation; accepted summaries and hypotheses are durable but unverified.

`Jarvis.prepare_world_scan/3` binds the missing/stale scan question to the exact
preview; `Jarvis.confirm/3` requires approval and `Jarvis.job/2` exposes its
receipt. The original `world_scan_proposal/3` remains an inert compatibility
API. No automatic acquisition is enabled.

For historical world-model commentary, use a named qualified local route:

```elixir
request = %Jarvis.Cognition.Request{
  id: "world-brief-1",
  kind: :brief_world,
  project_id: "menu-nook",
  route: "local-ollama"
}
{:ok, %{status: :accepted}} = Jarvis.submit_cognition(jarvis, request)
```

This request excludes live capture, note bodies and generic job receipts. It
includes recent accepted interpretations and their evidence, and returns
transient commentary with selected evidence references; neither text
nor a hypothesis is authoritative. It refuses cloud routes, even for preview.
The host must configure the route before starting Jarvis. See the repository's
`docs/WORLD_MODEL.md` for complete schema, policy and qualification details.

### Goals, tasks and corrections

The runtime tracks project changes and can request local interpretations. Explicit user goals, tasks and unresolved questions can
be retained; selected task context is frozen into subsequent activity
intervals without claiming actual work. User corrections supersede prior
model commentary. Use `Jarvis.intent/2`, `create_goal/4`, `create_task/4,5`,
`select_task/3`, `revise_task/5`, `create_question/4,5`, `revise_question/5`
and `correct_interpretation/4`. The host owns authorization and presentation.

### Resource revisions and reviewed reads

A host can register a resource and request an excerpt from a particular revision. Use `enroll_resource/6`, `observe_resource/4`, `resources/2`,
`prepare_resource_read/4` and `confirm/3`; the trusted host implements
`c:Jarvis.Host.Executor.read_resource/5`. Jarvis never resolves paths or chooses
an arbitrary file. Excerpts are bounded, tied to a reviewed revision and
interpreted on the same local route. Model questions remain tentative; use
`revise_model_question/5` for explicit user resolution or deferral. See the
repository world-model guide for the precise contract and qualification status.

Report an enrolled current resource on an active serialized host binding
with `Jarvis.Host.Stream.resource/3`; repeated reports refresh freshness,
not history. Resource observations and superseded revision metadata are
bounded and retain explicit task associations. Use `prepare_question_read/5`
for a host-selected reviewed read bound to an exact unresolved question;
acquired evidence is candidate support, not an answer. Omit the operation ID
with `prepare_resource_read/3` to allocate a durable never-reused ID and
bounded terminal read retention. Use `history/4,5` for bounded time-range
queries and deterministic consolidation of retained evidence.
Omit the ID with `Jarvis.prepare_world_scan/2` to share the managed read-only
retention policy. `Jarvis.activity_coverage/4` clips retained closed intervals
to a time range and merges overlaps, excluding interrupted boundaries from
totals; this measures observed interval envelopes, not actual work. Older
unpinned managed receipts expire; caller-assigned identities are preserved.

### Historical summaries

Request an explicitly bounded historical synthesis with
`Jarvis.request_history_summary/4` on the configured local structured route.
Read its durable result with `Jarvis.history_summary/3`, or list recent
syntheses with `Jarvis.history_summaries/2,3`. It compares at most six
selected retained records; the summary must cite at least two distinct
records. The latest accepted, uncorrected synthesis participates in local
world briefing, with an optional older distinct window adding cited evidence.
`world_model/3` exposes these in `continuity_summaries`. Each remains model
commentary, not an assertion, complete history or authorization. Underlying
evidence expiry or deletion invalidates dependent summaries and questions.
`question_groups` groups identical untouched open model questions for display
only, never for shared answers or approvals. Briefing includes a question
only with its complete retained support within its optional context budget.
See the world-model guide for limits.

For optional periodic synthesis, configure a local background route, then use
`Jarvis.configure_history_schedule/4` with expected revision `0` and fields
`%{"interval_ms" => 60_000, "lookback_ms" => 600_000}`. Inspect the current
revision, next due time and last evaluation with `Jarvis.history_schedule/2`.
Pass the current revision and `nil` to disable. This is separately opt-in per
project, survives restart, and only runs on the explicitly selected matching
route/model. Missed periods coalesce; unchanged evidence does not trigger
repeat inference. Pause or route change suspends scheduling; clearing history
or forgetting the project removes the schedule. No automatic resource reads.

### Visual review limits

A trusted host can review an explicitly selected PNG descriptor using
`Jarvis.prepare_visual_selection/5`, `Jarvis.confirm_visual_selection/4` and
`Jarvis.discard_visual_selection/3`. The descriptor includes a SHA-256 digest,
bounded dimensions and byte count, not pixels or a path. Review is volatile,
source/task/resource-bound, single-use and expiring. The receipt is inert
(`dispatchable: false`): no capture, image transport, inference or storage.
Jarvis does not ingest images. The synthetic Ollixir probe in the repository is qualification only.

## Task planning and purposeful acquisition

`Jarvis.revise_task_plan/5` stores explicit task prerequisites and an optional
user progress note linked to retained task-associated evidence. Create with
revision 0; later edits require the current plan revision. Prerequisites are
sorted unique same-project task IDs (at most seven), and cycles are rejected.
`Jarvis.task_plans/2` reports advisory readiness from user-established statuses.

The world model suggests missing resource excerpts from explicit task/resource
associations. A host can save a candidate for an exact open question and
resource revision with `Jarvis.plan_question_read/6`, then prepare it through
`Jarvis.prepare_planned_read/3`. Saving a draft has no execution effect;
confirmation of the exact read preview is still required. Revision changes,
acquired excerpts and history removal prune invalid drafts. See the world-model
architecture document for lifecycle and evidence semantics.

### Resume a task from retained evidence

`Jarvis.task_resume/3` returns a read-only continuation packet for an exact
project and task. It does not select or start the task. The packet includes
user-established status and goal, explicit prerequisite readiness, retained
progress support, two recent episodes, up to three distinct associated
resources and three open explicit questions. Historical task and resource
revisions are separate from the latest reported state; only excerpts acquired
under the same task are included. Retained counts and truncation indicate the
limits of the evidence. Resolve citations against the packet's `evidence`.
The selected task's packet is also included in `Jarvis.world_model/3` and may
enter local briefing as a complete evidence-bound unit when the budget permits.
No new execution authority or inferred completion is granted.

### Task-specific question and acquisition status

`Jarvis.task_questions/3` returns up to three retained task questions with
original evidence, explicit user answer status, exact read drafts, candidate
evidence and latest retained attempt status. Model questions are included
only when every original citation belongs to the same explicitly selected
task. Stale revisions remain distinct from current ones. Acquired evidence
from other tasks is excluded. The selected task's packet is also available
in `Jarvis.world_model/3`; local briefing admits it with complete support
when the budget permits. Suggestions and drafts grant no execution authority.

### Advisory next steps and reviewed task reads

`Jarvis.task_steps/3` returns up to six retained-evidence advisory steps for
an exact task, also available for the selected task in `world_model/3`.
Prerequisite and task status, asking the user, considering candidate evidence,
and considering a read target do not grant execution authority. Only a
current selected ready task's `review_saved_read` step can enter
`Jarvis.prepare_task_step/5` (default operation ID `:auto`). This returns the
ordinary exact preview requiring confirmation. Task context, prerequisite
state and saved plan changes revoke guarded previews and prevent stale
results entering knowledge. After restart, query steps again; review does
not survive restart. No model-written answer or implicit completion.

## Save a checkpoint and schedule a reminder

```elixir
args = %{"project_id" => "menu-nook", "text" => "Review the host contract"}
{:ok, preview} = Jarvis.prepare(jarvis, "note-1", "checkpoint.save", 1, args)
# Render preview.preview to the authenticated user; confirm only after consent.
{:ok, %{status: :accepted}} = Jarvis.confirm(jarvis, "note-1", preview.digest)
{:ok, job} = Jarvis.job(jarvis, "note-1")
```

Acceptance means a job was reserved, not that it has completed. Poll the job or
refresh the host projection. A receipt is created when it settles. Reminder
arguments are `project_id`, `label`, `due_at_ms` (UTC epoch milliseconds) and
`timezone` (display zone). Resolve ambiguous civil times in the host before
showing the approval. The runtime schedules due reminders and atomically records
an inbox item and generic tray outbox event. The host acknowledges transport and
actual presentation separately. Pending transport events take priority over
transport-only acknowledgments in the bounded outbox pull. Duplicate or older
acknowledgments do not rewrite the durable evidence. See `Jarvis.outbox/1` and
`Jarvis.acknowledge_notification/3`.

## Enable local inference

Host dependencies include `{:ollixir, "0.2.1"}` for Ollama. Configure and qualify
an actual on-device server before enabling the route:

```elixir
alias Jarvis.Cognition.{Request, Route}

client = Inference.Client.new!(
  adapter: Inference.Adapters.Ollixir,
  model: "your-installed-model",
  adapter_opts: [base_url: "http://127.0.0.1:11434"]
)

route = %Route{
  id: "local-ollama", mode: :local, client: client,
  destination: "http://127.0.0.1:11434", account: "local",
  qualified?: true, structured?: false
}
# Supply routes: [route] at instance startup.
request = %Request{id: "brief-1", kind: :brief_project, project_id: "menu-nook"}
{:ok, %{status: :accepted}} = Jarvis.submit_cognition(jarvis, request)
```

In this snippet `jarvis` must be an instance started with the configured route.
`qualified?` is an explicit operator attestation, not a locality test. The
binding independently restricts local endpoints and sets `require_local: true`.
Use the llama.cpp adapter with host dependency `llama_cpp_sdk` 0.2.0 at the
same seam. `Jarvis.Cognition.health/1` is a bounded-by-host probe to run in a
worker, not in a UI or ingress process.

Cloud Codex requires an explicitly qualified completion-only route, explicit
field selection and `prepare_cognition/2` plus `confirm/3`; it is never a local
fallback. Antigravity is deliberately unavailable with the pinned binding.
Structured drafts are independently validated and never automatically saved or
executed. Results are transient; authoritative records survive independently.

## Workflows

A recipe is a closed map with a title and one to eight steps. Each step contains
`capability`, `version`, and `args`. A stable prior-step `project_id` reference
can be resolved before approval; no dynamic program names, code, destinations,
branching, loops, or provider tools are allowed. Save through `workflow.draft@1`,
edit with `prepare_edit/5`, and run a specific revision with
`prepare_workflow/4` then `confirm/3`. `simulate_workflow/3` has no effects.
`project.verify@0` remains simulation only.

## Host controls

- `pause/1` invalidates sources and previews, denies new work and cancels
  managed waiters. External work already sent may remain uncertain.
- `resume/1` requires sources to reconnect; pending effects are never replayed.
- `snapshot/1` and `recall/2` are restricted host projections, not public URLs.
- `delete_record/3`, `clear_history/2` and `forget_project/2` remove logical
  records; pausing is required before clearing history or forgetting a project.
- No model can produce a consent grant. Same-VM callers remain trusted code.

### Coarse host activity stream

`Jarvis.Host.Stream.open/3`, `sample/2`, and `close/1` adapt an explicitly
pinned project and active/idle snapshots to canonical observations. Serialize
calls in one trusted host owner, discard the binding after failure, and reopen
only after a fresh authenticated and consented connection. The samples do not
establish foreground focus or work performed. `Jarvis.activity_history/2`
returns bounded durable intervals (not raw input). `Jarvis.Host.Stream.brief/4`
submits only the latest closed episode to an explicit configured local route;
check the correlated job/receipt with `Jarvis.job/2`. Commentary remains
volatile and separate from durable facts. No model-directed file access or
execution is enabled by this adapter.


### Scoped host presentation

`Jarvis.host_frame(server, project, token)` polls one explicitly displayed
project. Start with nil; `replace` carries the complete bounded world view
and next token, `unchanged` retains that exact cache, and `clear` carries
neither. Clear the cache on pause, scope switch, communication failure or
any error. Discard late responses from an old connection. The token changes
across restart and consent-session changes and is never approval. Review a displayed saved read using `prepare_frame_step/5-6` and `confirm/3`.
The former atomically rejects a stale scoped token and requires a current
reviewable step; the latter still needs deliberate exact-preview approval.
This trusted in-VM boundary is not a native UI or transport security layer.


For a serialized host cache, `Jarvis.Host.Presentation.open/2-3` pins a local
runtime PID and a project. `poll/1` returns `{:ok, :replace | :unchanged, cache}`
or `{:clear, reason, cache}`. `current/1` returns `{:ok, view, expires_at_ms}`
while the cache is fresh, otherwise `{:clear, reason}`. Poll before the
monotonic lease deadline; independently clear the actual display on expiry,
transport failure, local pause or revocation. Retain only the latest cache.
`clear/1` drops scope and `select/2` explicitly chooses an empty new scope.
`prepare/2-3` uses the exact current frame for a saved-read preview; display
and confirm that preview separately. This adapter starts no process and
never dispatches reads or persists display data. See the host handoff for
native lifecycle responsibilities.

## Packaging and handoff

From the repository root, use `elixir scripts/stage_hex.exs <fresh-directory>` to create a fresh,
self-contained package tree. Fetch dependencies and run tests there before
publishing. The staged package includes all core sources and the host example;
Weld verifies the package. Do not publish directly from the sibling-source
checkout.

The [engineering handoff](https://github.com/nshkrdotcom/jarvis/blob/main/docs/HANDOFF.md)
contains the full host boundary, API, persistence, route qualification and
acceptance requirements. The source tree is an implementation candidate, not a
claim of an installed Windows desktop product or completed release verification.

## License

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](LICENSE).
