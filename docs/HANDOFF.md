# JARVIS — Working desktop implementation and host handoff

**Current cross-repository source: D027 consolidated (D026 included).**

[WORK_MEMORY.md](WORK_MEMORY.md) documents the current connected work agent:
forward and reverse history, cold archive-v3, typed evidence investigation,
resource memory, local questions/citations/corrections, and verification.
The earlier portable WM status below is historical. The latest executed
installed baseline is D025, not D027. D027 is a single cumulative overlay
against D025; use the Menu Nook integrated qualifier after both commits.
No separate setup or new grant is required for the existing enrolled profile.


**Historical host integration reference | Jarvis 0.1.0**

For the latest portable buildout, use [WORLD_MODEL_STATUS.md](WORLD_MODEL_STATUS.md)
and [WORLD_MODEL.md](WORLD_MODEL.md). The current automatic interpretation
scheduler, reviewed resource-excerpt loop, source-bound resource history and
explicit task plans, acquisition drafts, managed reviewed scans and clipped
activity coverage and evidence-bound longitudinal synthesis extend the earlier on-demand-only model; prior host integration
claims below are historical, not qualification of this iteration. Menu Nook is
out of scope for the current isolated Ubuntu buildout.

The historical revision described below adds the [world-model first slice](WORLD_MODEL.md) on
baseline `b3b3d6fbecd624db57ab19f25a5e4dc1e0257a16`, which already includes
host stream and session review changes. This handoff retains earlier host
integration guidance; historical host status is not fresh qualification.
See [QUALIFICATION.md](QUALIFICATION.md) for the current build status. There
are no source deletions in the 2026-12-07 overlay.

## 1. Decision and scope

Jarvis is a platform-independent, host-embedded cognitive runtime. It is not a
Windows executable, a chat session, a native input logger, or an autonomous
shell. Its enduring assets are the deterministic kernel, project world model,
private memory, reviewed capabilities, jobs and receipts. Local and cloud models
are replaceable completion services.

The earlier implementation implemented the portable portions of the supplied
`00100_JARVIS_WORKING_DESKTOP_ARCHITECTURE.md`, on top of the supplied
`jarvis-20261205-170003.zip` checkout. It preserves the existing repository,
poncho source layout, logo, MIT licensing, maintainer projects, Blitz and Weld.
The archive is a complete source tree, not a Git-history export or a release
binary. Extract into a fresh directory and compare against the checkout before
committing. Preserve all tracked baseline sources, including the existing future backend
contract. The app version remains 0.1.0; the implementation is unreleased.

| Deliverable | Status in this archive |
| --- | --- |
| Platform-neutral world and observation contracts | Implemented |
| Explicit project enrollment, pin/activity, recall, gaps and heartbeat expiry | Implemented |
| Durable semantic focus boundary and restart recovery | Implemented |
| SQLite store contract and Exqlite binding | Implemented, driver/release unqualified |
| Real read-only scan integration | Implemented host behaviour and reference Git scanner; Nook enrollment adapter pending |
| Checkpoints, reminders, inbox, outbox, delivery acknowledgment | Implemented |
| Approval-bound dispatch, operation deduplication, workflow drafts/revisions/runs | Implemented |
| Simulation and uncertain outcome reconciliation | Implemented within the closed catalog |
| Inference 0.6.0 completion worker and mock integration | Implemented, live routes unqualified |
| Ollama and llama.cpp local profiles | Configurable, require host SDKs and qualified local server |
| Codex cloud profile | Configurable but denied unless explicitly qualified and completion-only is reported |
| Antigravity | Refused until a released compatible completion-only binding exists |
| Native C activity producer, authenticated pipe, NookDesktop console, tray integration | Host-repository work; not part of this archive |
| Real verification recipe, arbitrary external mutation, voice, automatic IDE attribution | Deliberately out of first product scope |

This is source implementation, not a claim that Elixir compilation, ExUnit, SDK
integration, SQLite on Windows, or native transport have passed. The tests
provide a concrete qualification suite. No live model was called, dependency
lock was fabricated, or package published in preparing the archive.

## 2. Repository and dependency boundaries

```text
menu-nook/                       separate repository (not modified)
  src/                           C17 / Win32 tray and activity producer
  protocol/                      native wire contracts
  sdk/provider/                  legacy local provider SDK
  examples/desktop/              Elixir host and bundled Windows release
    mix.exs                      depends on :jarvis and enabled provider SDKs
    lib/                         native transport, authentication, UI, registry

jarvis/                          THIS repository
  mix.exs                        Blitz maintainer workspace only
  mix.lock                       existing maintainer lock
  apps/jarvis/
    mix.exs                      sole public runtime library
    lib/jarvis.ex                public explicit-instance facade
    examples/git_scan.exs        reference host adapter, not core runtime
    test/                        replay, integration, SQLite and mock tests
    assets/jarvis.svg             existing 200px logo
    README.md, LICENSE, CHANGELOG.md
  core/
    jarvis_contracts/            data contracts and host behaviours
    jarvis_core/                 pure reducers, ledger, policy, recipe validation
    jarvis_runtime/              OTP owner, store contract and implementations
    jarvis_cognition/            task envelope, route and Inference binding
  scripts/stage_hex.exs           self-contained package stage
  build_support/weld.exs         existing packaging verification config
  tools/maintainer/              existing Weld maintainer project
  docs/HANDOFF.md                this document
```

There is one deployable BEAM for the integrated Nook product, not another
independent Jarvis daemon. Jarvis starts no instance when the dependency loads.
A trusted host starts an explicit profile through a supervision tree. The
runtime starts one linked bounded `Task.Supervisor`; failure of either is a
profile failure, and the host restarts the instance. The state owner owns all
admitted live state and all writes to its store. Expensive scans and completion
calls happen outside the state owner. No dependency points from Jarvis to Nook,
Win32, Phoenix or application-specific native adapters.

Pinned direct Jarvis dependency: `inference` 0.6.0. The optional store driver
is `exqlite` 0.40.0. Provider SDKs and release dependency locks belong in the
host application. Existing Blitz and Weld manifests are retained. A full
checkout can be consumed as a path or pinned Git dependency with
`subdir: "apps/jarvis"`; do not sparse-checkout only the app directory. Stage
for Hex to copy sibling `core/` sources into the package.

## 3. Architecture and trust zones

```text
WINDOWS INTERACTIVE SESSION

  C native host                     User
  +-------------------+                |
  | tray / controls   |<---------------+
  | coarse activity   |  explicit interaction
  | local stop        |
  +---------+---------+
            | A: authenticated native protocol (host work)
  +---------v---------------------------------------------------------+
  | NookDesktop host / one BEAM release                               |
  | Native transport | session pairing | project path registry        |
  | Approval UI | host policy | scan adapter | presentation           |
  +---------+---------------------------------------------------------+
            | B: typed Jarvis host facade
  +---------v---------------------------------------------------------+
  | JARVIS INSTANCE                                                   |
  |  Z0 ingress validation                                            |
  |       |                                                          |
  |  Z1 private ledger/world -----> Z2 deterministic authority        |
  |       |                              |                           |
  |       v                              v                           |
  |  Z3 context compiler           Z4 reviewed dispatcher             |
  |       |                              |                           |
  |       +--> local completion          +--> internal records        |
  |       |       |                      +--> host read-only scan    |
  |       |       +--> validated result  +--> generic outbox         |
  |       v                                                          |
  |  Z5 reviewed disclosure ----> qualified cloud completion         |
  |                                      |                           |
  |                   Z6 restricted host projections <---------------+
  +-------------------------------------------------------------------+
```

Boundary A is a process and authenticated transport boundary. Boundary B is a
logical application contract. The zones inside a shared BEAM are information-
flow and authority disciplines, not separate OS security principals. Arbitrary
malicious in-VM code can bypass normal public APIs, inspect state, or invoke
internal modules. If that is in scope, enforce egress and execution outside the
VM under distinct restricted identities/OS policy. A same-user ACL or loopback
address by itself is not strong peer authentication or a sandbox.

Authority is conjunctive: valid typed request AND enrolled project AND current
mode AND configured capability AND valid approval where required AND host
permission AND underlying OS permission. A denial anywhere is terminal. The
model never supplies approval, native process names, an endpoint, a credential,
or arbitrary executable code. Explicit user intent is independent of passive
observations. The host may tighten Jarvis policy; it cannot override a rejection.

## 4. Instance configuration and public facade

Start explicitly under the host supervisor:

```elixir
children = [
  {Jarvis,
   name: NookDesktop.Jarvis,
   profile: "desktop",
   sources: ["desktop"],
   projects: enrolled_project_ids,
   store: {Jarvis.Store.SQLite, private_db_path},
   executor: {NookDesktop.ProjectScanner, private_registry_handle},
   routes: configured_routes,
   source_ttl_ms: 15_000,
   enabled_capabilities: [
     "project.scan", "checkpoint.save", "reminder.create",
     "notification.show", "workflow.draft", "project.verify"
   ],
   allow_scan_without_approval: true}
]
```

The example references future NookDesktop modules; only Jarvis types and the
portable example scanner are shipped. The host must pass an opaque registry
handle, not the checkout catalog, as executor configuration. The source list
and project list are explicit startup enrollment. A stored project does not
automatically gain current enrollment. `Jarvis.Host.options/3` can assemble
validated startup enrollment from a host behaviour. Configure separate profile
IDs and private databases for separate users/profiles.

| Option | Default / interpretation |
| --- | --- |
| `name`, `id` | Optional GenServer name and child-spec identity |
| `profile` | `"default"`; opaque ID, bound to the ledger |
| `sources`, `projects` | Empty lists; 32 sources and 256 live projects maximum |
| `episode_limit` | 64, range 0–256; zero disables retained focus intervals |
| `source_ttl_ms` | 15 seconds; host heartbeat cadence must be comfortably shorter |
| `store` | `{Jarvis.Store.Memory, nil}`; explicitly choose SQLite for durability |
| `executor` | None; scan unavailable unless a trusted executor is configured |
| `routes` | Empty; no inference dispatched without configured route |
| `test_mode` | False; only explicit test mode admits the Inference Mock adapter |
| `enabled_capabilities` | `:all` or closed list of catalog IDs; unknown IDs refused |
| `allow_scan_without_approval` | True for explicit trusted-host read-only scan; false requires preview |
| `clock`, `wall_clock` | Monotonic and UTC millisecond clock functions; inject in tests |

### Public host API

All calls take the explicit runtime instance first. Normal return shapes are
`:ok`, `{:ok, value}`, or `{:error, reason}`. A GenServer call timing out is not
proof the operation was never admitted; reconcile using its operation ID.

| Interface | Meaning |
| --- | --- |
| `start_link/1`, `child_spec/1` | Explicit profile lifetime |
| `connect_source/2` | Open an enrolled source and return fresh generation |
| `disconnect_source/3` | Invalidate exactly that generation |
| `ingest/2`, `ingest_batch/2` | Canonical admission; batch 1–32 is atomic |
| `enroll_project/2` | Trusted host declaration of an opaque project ID |
| `snapshot/1` | Runtime state and route descriptions; private host projection |
| `recall/2` | Per-project facts, latest checkpoint/episode, reminders, focus state |
| `world_model/2,3` | Bounded project graph, evidence, history, unknowns and suggestions |
| `world_scan_proposal/3` | Inert read-only scan candidate, requires existing prepare/confirm |
| `command/2` | Compatibility project status or inert verification proposal |
| `scan/3` | Explicit trusted host read-only request; asynchronous job |
| `prepare/5`, `prepare_proposal/2` | Validate candidate operation, return exact preview |
| `prepare_edit/5` | Review edit to a specified workflow revision |
| `prepare_workflow/4` | Review run of a specific saved recipe revision |
| `simulate_workflow/3` | Resolve and validate recipe without effects or durable job |
| `prepare_cognition/2` | Review task and selected disclosure scope |
| `submit_cognition/2` | Explicit local or test completion; cannot submit cloud |
| `confirm/3`, `deny/2` | Trusted-host consent/denial of that preview |
| `job/2` | Durable metadata and receipt; bounded transient completion result |
| `list/3` | Project-scoped jobs, workflows, checkpoints or reminders |
| `outbox/1`, `acknowledge_notification/3` | Generic display intent and host/native display evidence |
| `cancel/2`, `pause/1`, `resume/1` | Revoke pending authority, stop waiting, reconnect sources |
| `reconcile_scan/4` | Trusted host evidence for an uncertain read-only scan |
| `delete_record/3`, `clear_history/2`, `forget_project/2` | Explicit logical deletion; forgetting requires pause |
| `tick/1` | Temporal maintenance, including deterministic test-clock wake |

The `Jarvis.Cognition.prepare/4` and `complete/3` modules are internal binding
functions, not public authority APIs. Hosts must route all UI and native task
requests through the instance facade. Do not expose arbitrary module calls,
`:sys` access, a shell, a remote IEx console, or a direct inference endpoint.

## 5. Boundary A: native C <-> NookDesktop

### 5.1 Keep legacy capture and providers separate

Menu Nook's existing developer capture pipe and provider-v1 loopback API are
not the production private-data protocol. Preserve the diagnostic dashboard at
`/` and its tests, but do not subscribe Jarvis to the raw capture stream. Add a
separate activity profile containing only a full initial session/activity
snapshot and subsequent state transitions plus heartbeat. Keep clipboard
content, raw key and mouse records, titles, paths, process IDs and idle ages out
of the production Jarvis payload. No continuous typed-text reconstruction.

Proposed native transport: a dedicated local pipe, owner-scoped ACL and remote
client rejection, explicit enrollment and a per-launch secret provisioned over a
trusted channel. Authenticate both peer roles and bind the handshake to boot
identity, negotiated protocol version and fresh session nonce. Treat same-user
processes as trusted peers until stronger OS isolation is qualified. Do not place
long-lived credentials in URLs, logs or public tray configuration. Reject
unknown versions, unknown channel/direction, unbounded frames and extra fields.
Apply message size limits before decoding. This protocol is not implemented in
Jarvis; it belongs in the Nook repository.

### 5.2 Logical channels

| Direction / channel | First messages | Semantics |
| --- | --- | --- |
| C -> host / activity | `activity.snapshot`, `activity.changed`, heartbeat | Coarse state, boot + sequence, loss invalidates current focus |
| C -> host / control | `pause`, disconnect, health | Independent prioritized control, local pause stops producer first |
| C -> host / commands | `open_console`, optional `request_briefing` | Closed explicit user intent, never ambient observation authority |
| Host -> C / presentation | `status.changed`, `reminder.ready`, `show_console` | Fixed route, plain text, opaque reminder ID, generic label |
| C -> host / receipts | transport acceptance, display acknowledgment | Separate transport admission from actual presentation |
| Bidirectional future effects | registered versioned native intent and receipt | Exact arguments, target/session/expiry, independent native policy; no general RPC |

Example activity frame (illustrative host-owned schema):

```json
{
  "version": 1,
  "channel": "activity",
  "type": "activity.snapshot",
  "boot_id": "native-boot",
  "session_id": "paired-session",
  "sequence": 1,
  "body": {"session": "active", "engaged": true}
}
```

The project pin is supplied by the authenticated host user interaction, not by
native titles or process-name heuristics. Native sequence is distinct from the
canonical Jarvis sequence. The host owns the native peer handshake, heartbeat
and gap detector. On native loss, call `disconnect_source/3` immediately; do
not let a lost frame extend inferred focus. On reconnect obtain a fresh runtime
generation, seed session/workspace/activity in that order, then translate
canonical sequence numbers from one onward. Do not reuse native boot IDs as
Jarvis generations. Coalesce replaceable activity states only with explicit
resynchronization. Use a bounded queue/credit or pull discipline; GenServer.call
alone does not bound a malicious or fast producer's mailbox.

Native pause invalidates transport authority locally even if BEAM is frozen.
The host then calls `Jarvis.pause/1` when possible and stops new presentation or
effect dispatch. Terminating a waiter is not proof an already-started remote
operation stopped. A process-level kill switch and worker containment are host
responsibilities; no blanket administrator privilege is necessary.

### 5.3 Console pairing and audience restrictions

Add authenticated `/jarvis` beside the existing diagnostics route. Require a
short-lived one-use pairing code obtained via deliberate native UI action,
bounded browser session, origin and CSRF checks. Never make the private console
available merely because it is bound to localhost. A legacy provider menu can
show generic state and open the fixed console route, not private project text.
Only the authenticated console can present notes, facts, workflow previews,
receipts or cognitive results. Render model output as escaped text/data, not
HTML, generated URL or executable command. Do not place private records on the
legacy PubSub topic, telemetry events or unauthenticated routes.

## 6. Boundary B: observation admission and world state

Canonical observation struct:

```elixir
%Jarvis.Observation{
  source_id: "desktop", generation: generation, sequence: 1,
  kind: :session, data: %{state: :active}
}
```

Only the following exact bodies are admitted:

| Kind | Body | Meaning |
| --- | --- | --- |
| `:session` | `%{state: :active | :idle | :locked | :unknown}` | Session availability |
| `:workspace` | `%{project_id: opaque_id_or_nil}` | Explicit project pin or clear |
| `:activity` | `%{engaged: boolean}` | Thresholded activity, not typed content |
| `:heartbeat` | `%{}` | Freshness of the authenticated source |

IDs are bounded ASCII identifiers, not paths. Sequence is positive and strictly
increasing within the current generation. Extra keys, unknown projects, stale
sequences and stale generations are rejected. `Jarvis.Host.Activity.seed/5`
creates the canonical ordered initial snapshot. `ingest_batch/2` commits a
bounded batch as one transition; a rejected item leaves the previous state
unchanged.

```text
native reconnect -> fresh canonical generation -> seed session/pin/activity
                                  |
                   session active + enrolled pin + engaged
                                  |
                         observed focus interval
                                  |
     idle / lock / pin switch / source gap / timeout / pause / disconnect
                                  |
                close at known observation boundary
```

A pin alone does not start focus. Active engagement is required; idle closes
it, and lock clears live pin attribution until the host seeds a new workspace.
Loss/expiry closes at the last known observation, not the later timeout or
reboot. `recall` reports `focus.state` as `observed`, `not_observed` or `unknown`.
The host should display "observed focus", never a claim the person worked the
whole interval. The current implementation uses a runtime monotonic-to-UTC
anchor for interval timestamps; wall clock adjustments can affect displayed
civil timestamps, not duration. Reminders use the actual wall clock instead.

Pure `World` transitions are replayable without any runtime, model or OS call.
Live sources and their generations are not restored. Only semantic boundaries
and closed episodes are durable. An incomplete interval has a coarse durable
marker updated at its start and at most once per five-second advancement. On
restart it becomes an `incomplete` episode ending at the recorded boundary.
There is no raw observation journal. A host freshness timeout defaults to 15s;
heartbeat every 2–5s is an appropriate initial native setting.

## 7. Project enrollment, scan and recall

The host maintains the private mapping `project_id -> selected working checkout`.
Enrollment should be a deliberate user selection and validation of a local
checkout, not inferred from a process name or window title. Jarvis persists only
opaque IDs, admitted facts and user-reviewed content. The host owns file
permissions, symlink/junction validation, local-drive restrictions and removal
of the enrollment mapping when forgetting a project.

`Jarvis.Host.Executor.scan/3` receives `(project_id, operation_id, config_handle)`
and returns exactly:

```elixir
{:ok, %{
  "branch" => "main", "staged" => 2, "modified" => 3,
  "untracked" => 1, "conflicted" => 0
}}
```

Detached HEAD may use `"branch" => nil`. Counts are bounded nonnegative integers;
branch text is bounded private data, not instruction or authority. The state owner
adds scan time on settlement, stores facts atomically with the receipt, and
marks facts stale after failure, restart or age over five minutes in recall.
An absent scan remains absent, not a zero-count claim. A second concurrent scan
of the same project is refused by the dispatcher.

`apps/jarvis/examples/git_scan.exs` is a reference host implementation. It uses
an absolute trusted Git executable, host-owned Agent registry, fixed read-only
status flags, direct port spawning without a shell, output cap (256 KiB), and
10s deadline. It disables fsmonitor and optional Git locks, ignores submodules,
counts porcelain-v2 NUL records, and discards filenames/upstream information.
It is not an OS sandbox or a replacement for host path qualification. A Port
close is not guaranteed descendant termination; the Windows production host
must independently manage worker containment and cleanup where needed.

```elixir
Code.require_file("examples/git_scan.exs")
{:ok, registry} = Agent.start_link(fn ->
  %{git: System.find_executable("git"),
    projects: %{"nook" => trusted_absolute_checkout}}
end)
# Supply executor: {Jarvis.ExampleHost.GitScan, registry} at startup.
{:ok, %{status: :accepted}} = Jarvis.scan(jarvis, "scan-1", "nook")
{:ok, projection} = Jarvis.recall(jarvis, "nook")
```

`recall` returns current admitted scan facts, latest checkpoint, most recent
closed episode, up to 16 reminder definitions ordered by due time, and focus
state. Full project-scoped checkpoint/reminder/workflow/job lists are separate.
The host may provide additional project display labels locally; this first core
uses opaque project IDs. A private host mapping is never sent to inference.

## 8. Durable state and scheduling

`Jarvis.Store` defines `open/1`, `load/1`, `save/3`, and `close/1`. The store must
atomically compare the expected prior revision and commit the entire next state.
The runtime owns a single connection for its profile. `Store.Memory` is useful
for tests but has no restart guarantee. `Store.SQLite` uses Exqlite 0.40.0,
parameterized statements, a bounded JSON document and revision CAS. Schema 1
uses one `jarvis_ledger` aggregate row (id, revision, payload) rather than a
premature table per feature. A single SQL update commits job, record, receipt and
outbox together. WAL and synchronous FULL are requested; the host must qualify
filesystem, SQLite build and crash behavior. A second writer is unsupported and
conflicting writes fail closed. No unsafe term deserialization or dynamic SQL.

```text
schema 1
  profile, revision
  projects        opaque IDs + scan facts + stale state
  checkpoints     explicit reviewed notes and UTC timestamp
  episodes        bounded closed semantic intervals
  open_focus      minimal crash-recovery interval markers
  reminders       scheduled / ready, due UTC + display timezone
  workflows       current revision + immutable previous recipes
  jobs            operation ID + intent/approval digest + step/status
  receipts        settled outcomes, including simulation and uncertainty
  outbox          generic reminder ID + delivery state
```

Persisted job metadata includes a context digest and nonsecret route description
for cognition; not raw prompt, provider transcript, full completion, private
catalog, credentials, or session authority. Approved checkpoint text, reminder
label and saved recipe literals are intentionally local persistent content.
Cognition outputs remain in bounded volatile result storage. The database must
be kept in a private host directory outside Git. WAL, backups, paging, crash
dumps and device encryption are separate privacy concerns; logical deletion
is not secure physical erasure. `secure_delete` does not erase backups or all
WAL history. Profile IDs are checked on load. There is no migration from an
unreleased prior durable schema; future upgrades must implement and qualify
migrations before use.

Retention: 32 sources, 256 live projects, 0–256 episodes (default 64), 2,048
records per primary collection, 4,096 operation IDs/receipts, 32 recipe
revisions, 16 MiB serialized ledger. Preview and result caches are bounded
separately. The runtime refuses new records/jobs at limits rather than silently
evicting idempotency history. Forgotten projects retain minimal operation-ID
and digest tombstones so IDs cannot be replayed; the host may reset/archive a
whole profile only with explicit consent and a new operation ID namespace.
The schema and caps are a first-product design, not a performance benchmark;
profile the aggregate-row writes before switching to normalized tables.

The scheduler wakes for the next reminder, source expiration or preview expiry,
with a periodic clock-change check. It does not prompt a model on a timer.
A due reminder transitions to ready and creates its outbox item in the same
commit. While paused, new dispatch and outbox delivery stop; overdue reminders
become ready after resume. Restart restores checkpoints, recipes, reminders and
outbox, marks pending/running operations uncertain and marks prior scans stale.
No automatic replay of ambiguous operations. Store write failure pauses the
runtime, revokes previews, stops managed waiters and denies resume until the
profile is restarted with a healthy store. The last committed state is retained.

## 9. Capability registry, previews, approvals and receipts

| ID | Version | Placement and result |
| --- | --- | --- |
| `project.scan` | 1 | Host read-only adapter, fresh/stale project facts |
| `checkpoint.save` | 1 | Atomic internal note record |
| `reminder.create` | 1 | Atomic internal scheduled reminder record |
| `notification.show` | 1 | Scheduler-only generic outbox projection and host acknowledgment |
| `workflow.draft` | 1 | Atomic save of validated recipe or explicit revision edit |
| `project.verify` | 0 | Simulation-only receipt in `sim-` namespace; never actual test status |

The closed catalog includes input field lists and effect category. A host can
disable catalog entries at startup and require review even for scans. New
primitive effects require reviewed implementation, validator, target rules,
verifier and host registration in a future revision; a model can only compose
existing operations. The initial native protocol cannot invoke arbitrary C
functions or shell commands.

```text
prepare exact args -> validate enrollment/capability/policy -> preview
    |                                                       |
    |                                            authenticated user
    |                                                       |
    +<---------- confirm operation ID + matching digest -----+
                  |
                  v
        revalidate mode/session/expiry/revision/scope
                  |
        commit pending job with stable operation ID
                  |
        dispatch fixed operation / worker
                  |
        atomically settle record + job + receipt
                  |
             read-only projection
```

Use globally unique opaque request/operation IDs within a profile. IDs are
ASCII up to 64 bytes. `step-` and `sim-` prefixes are runtime-reserved. A preview
expires after 60 seconds, is bound to profile, runtime session, operation ID,
policy version, exact rendered body and monotonic expiry; the SHA-256 digest is
an equality check, **not a secret or authentication proof**. The host supplies
actual human consent through the paired console. No observation, model response,
transport receipt, or saved draft can stand in for it. Confirmation revalidates
current enrollment, mode, capability availability, recipe revision and cognitive
projection. The host should invalidate session authority via pause when the
paired authorization UI/session is revoked. Repeated same-intent requests return
existing job information; conflicting reused IDs are rejected. Repeated valid
confirmation of an already reserved operation does not re-execute it.

Internal records and receipts commit together. External scan pending state
commits before dispatch. Job acceptance is distinct from settlement. Jobs may
be `pending`, `running`, `verified`, `failed`, `cancelled`, `uncertain`,
`simulated`, `completed` (cognition), or `stale` (changed cognitive context).
`verified` means the registered operation produced its expected bounded evidence,
not a proof of arbitrary external behavior. An interrupted/timeout scan has
uncertain outcome until trusted host evidence is submitted. Reconciliation
accepts a bounded scan result for the same uncertain read-only operation with an
observed UTC timestamp between creation and now, no older than existing facts.
No replay or automatic continuation of its parent workflow. A simulation never
updates real verification status. `Jarvis.Receipt.from_record/1` converts a
bounded receipt map to a typed receipt without atomizing untrusted strings.

## 10. Recipes, draft authoring and execution

First-release recipes are linear, 1–8 steps, one enrolled project, manual
trigger. A canonical saved recipe contains title, trigger, fixed empty external
input schema and resolved versioned steps. The host collects all necessary input
values before review. The only prior-step typed reference supported now is a
stable `project_id` reference to an earlier step, resolved to the enrolled ID
before approval. Arbitrary runtime-dependent output references would invalidate
exact-argument preview and are refused in v1. More complex typed references,
branching, schedules that run effects, and reusable input parameters belong in a
future separately reviewed workflow contract.

```elixir
recipe = %{
  "title" => "Wrap up",
  "steps" => [
    %{"capability" => "project.scan", "version" => 1,
      "args" => %{"project_id" => "nook"}},
    %{"capability" => "checkpoint.save", "version" => 1,
      "args" => %{"project_id" => %{"step" => 0, "field" => "project_id"},
                  "text" => "User-reviewed note"}},
    %{"capability" => "reminder.create", "version" => 1,
      "args" => %{"project_id" => "nook", "label" => "Review",
                  "due_at_ms" => resolved_utc_ms, "timezone" => "Pacific/Honolulu"}}
  ]
}
{:ok, _} = Jarvis.simulate_workflow(jarvis, "nook", recipe)
{:ok, save} = Jarvis.prepare(jarvis, "draft-1", "workflow.draft", 1,
  %{"project_id" => "nook", "recipe" => recipe})
# Show save.preview to the user; confirm after review.
{:ok, _} = Jarvis.confirm(jarvis, "draft-1", save.digest)
# Wait for durable save receipt before preparing a run.
{:ok, run} = Jarvis.prepare_workflow(jarvis, "run-1", "draft-1", 1)
# Show run.preview with every effect and argument; ask for separate approval.
{:ok, _} = Jarvis.confirm(jarvis, "run-1", run.digest)
```

Use `prepare_edit/5` with the expected current revision to create the next
revision; restoring an old recipe is a new edit, not reuse of an old authority
grant. A run references a specific current revision and checks it before every
step. Each step gets a stable deterministic ID derived from parent operation
and index. Steps execute sequentially, with individual durable receipt and
parent step progress. A failed/uncertain step stops the run; completed earlier
steps are not rolled back automatically. `simulate_workflow/3` never dispatches,
saves, creates a reminder or writes a verified receipt. A confirmed recipe
containing `project.verify@0` records explicitly simulated verification while
other approved real steps may execute; the parent is marked simulated, not
fully verified. UI must distinguish whole-recipe simulation from a mixed run.

## 11. Cognition and information-flow controls

The local model is optional. L0 retains all useful project facts, manual
commands and workflows without inference. The user explicitly requests one
completion (`brief_project` or `draft_workflow`); no infinite agent loop or
background scanning of private input. `Jarvis.Cognition.Request` carries ID,
kind, project, optional route, selected fields, optional user instruction and
bounded timeout. The context compiler chooses only the projected fields for that
project: `project_id`, `facts`, `checkpoint`, `last_episode`, `reminders`, `focus`.
Project/branch strings and notes are data, not instructions. No private path
registry, credentials, raw input or provider transcript is in the projection.
Explicit user instruction or reviewed notes may themselves contain secrets;
the host must display exact outbound text for cloud approval, not rely on a
model to redact its own input.

```text
explicit task
  -> select configured route (local by default; no remote fallback)
  -> bounded purpose-specific context + evidence refs
  -> local direct request OR cloud preview + explicit confirmation
  -> reserve durable job
  -> supervised Inference.complete(client, messages, opts)
  -> validate text or structured recipe; reject tool calls
  -> recompute relevant context digest; discard stale result
  -> transient attributed result, durable job settlement
```

The worker uses `Inference.Message`, `Inference.Client`, `Inference.complete/3`,
`Inference.Response` and Inference's capability checks. Task-level context cap
24KB, output cap 16KiB, max_tokens 2,048, timeout range 100ms–120s (default 30s).
Four active jobs/workflow runs maximum; no unbounded queue. Time limits bound
Jarvis waiting, not provider billing or remote compute. Results are commentary
or validated drafts, never authoritative facts or executable tools. Draft
schema selects enabled/available primitives; reject unadvertised capabilities,
unknown versions, malformed fields and unapproved project references. Structured
support requires host qualification and affirmative advertised schema support;
never turn unsupported structured output into an executable prose interpretation.
For missing checkpoint/time values the host must collect explicit values before
approval. A natural-language reminder is an authoring request, not a schedule
until a resolved UTC instant and label are reviewed.

### 11.1 Local binding

Host dependencies for the first release:

```elixir
[
  {:jarvis, path: "../jarvis/apps/jarvis"}, # adjust for actual repo location
  {:exqlite, "0.40.0"},
  {:ollixir, "0.2.1"}
  # optionally {:llama_cpp_sdk, "0.2.0"}
]
```

```elixir
client = Inference.Client.new!(
  adapter: Inference.Adapters.Ollixir,
  model: installed_model,
  adapter_opts: [base_url: "http://127.0.0.1:11434"]
)
route = %Jarvis.Cognition.Route{
  id: "ollama-local", mode: :local, client: client,
  destination: "http://127.0.0.1:11434", account: "local",
  qualified?: true, structured?: false
}
# supply routes: [route] to Jarvis startup
```

For llama.cpp use `Inference.Adapters.LlamaCpp` and a configured explicit
loopback endpoint (e.g. 127.0.0.1:8080). The host owns service startup, model
installation and health probing. Qualify the actual process and endpoint; a
loopback proxy can forward remotely. Route validation rejects nonliteral
loopback addresses, prebuilt client overrides, nested client options and
injectable SDK modules for local profiles. Only `:base_url` and optional
`:api_key` are admitted adapter options; client defaults must be empty. At
worker dispatch `Inference.locality(client)` must be `:local`, and the call
passes `require_local: true`. The host may use `Jarvis.Cognition.health/1`
inside a bounded external task; it returns a reduced health result, not raw
provider data. A successful health probe is not a guarantee of compute locality
or successful completion of a selected model.

```elixir
request = %Jarvis.Cognition.Request{
  id: "brief-1", kind: :brief_project, project_id: "nook"
}
{:ok, %{status: :accepted}} = Jarvis.submit_cognition(jarvis, request)
# Poll Jarvis.job(jarvis, "brief-1") until settled.
```

The host displays route, evidence fields/references and the attributed result.
If the model server is unavailable, failure is bounded and L0 remains useful.
The selected released local and ASM completion bindings use the legacy
`complete/3` path. No claim of physical provider stop is made; timeouts or kill
of the supervised waiter yield uncertain status where applicable. Only adopt
`Inference.start/cancel/await/close` when the actual enabled route demonstrates
the execution-handle and settlement contract, not just a cancel acknowledgement.

### 11.2 Explicit cloud review

Codex candidate binding: `Inference.Adapters.ASM`, `provider: :codex`,
`admitted_kinds: [:agent_session]`; host packages `agent_session_manager` 0.17.7
and `codex_sdk` 0.22.0. Enable only after the pinned combination proves a dedicated
completion-only execution context on Windows, without checkout/tool exposure,
with actual provider account selection. No inherited agent session, injected
ASM module, provider tools, dynamic tools, or session IDs are admitted. The
binding independently checks Inference's advertised `:completion_only`
capability before dispatch. `qualified?: true` is a trusted operator
attestation; Jarvis cannot prove that the underlying account/CLI is isolated.
It is not acceptable to set it merely to make an unqualified route work.

The destination and account fields are reviewed nonsecret route descriptors;
never encode credentials or token-bearing URLs in them. The host must bind them
to the actual configured destination/account. Clients are fixed at startup.
A cloud task must name the configured route explicitly and select its fields.
It is never dispatched from `submit_cognition/2`.

```elixir
req = %Jarvis.Cognition.Request{
  id: "cloud-1", kind: :brief_project, project_id: "nook",
  route: "codex-qualified", fields: ["facts", "checkpoint"]
}
{:ok, preview} = Jarvis.prepare_cognition(jarvis, req)
# Show preview.preview.request.messages, route, response format and options.
# Review actual content, destination, account, task purpose and expiry.
# Confirm only after deliberate consent to those exact fields.
{:ok, _} = Jarvis.confirm(jarvis, "cloud-1", preview.digest)
```

The preview contains the exact application-level messages and completion
options plus evidence/route metadata. The provider adapter may transform these
into its own wire representation; this is not a packet capture or proof of
provider-side retention. The context digest binds the selected data, messages,
purpose, route/account/model, output format and budget. On confirmation and
settlement, recompute from the current project projection; changed data rejects
approval or marks the result stale. A cloud result cannot declassify other
memory, propose a new route or invoke tools. No automatic fallback. Antigravity
`antigravity_cli_sdk` 0.5.0 is not enabled because Inference 0.6.0's ASM adapter
refuses its completion-only profile. Keep unavailable until a released
combination actually advertises and demonstrates support.

### 11.3 SDK qualification references

The binding was written against the architecture's pinned versions and the
provided Inference source revision. Relevant references:

- [Inference 0.6.0](https://hex.pm/packages/inference/0.6.0) and
  [client/adapter guide](https://github.com/nshkrdotcom/inference/blob/6d8d5a10b2461a26636a8c85c3edfefe53b57f45/apps/inference/guides/clients_and_adapters.md).
- [Pinned facade](https://github.com/nshkrdotcom/inference/blob/6d8d5a10b2461a26636a8c85c3edfefe53b57f45/apps/inference/lib/inference.ex),
  [response format](https://github.com/nshkrdotcom/inference/blob/6d8d5a10b2461a26636a8c85c3edfefe53b57f45/apps/inference/lib/inference/response_format.ex),
  [ASM adapter](https://github.com/nshkrdotcom/inference/blob/6d8d5a10b2461a26636a8c85c3edfefe53b57f45/apps/inference/lib/inference/adapters/asm.ex).
- [Ollixir 0.2.1](https://hex.pm/packages/ollixir/0.2.1),
  [llama.cpp SDK 0.2.0](https://hex.pm/packages/llama_cpp_sdk/0.2.0),
  [ASM 0.17.7](https://hex.pm/packages/agent_session_manager/0.17.7),
  [Codex SDK 0.22.0](https://hex.pm/packages/codex_sdk/0.22.0),
  [Antigravity SDK 0.5.0](https://hex.pm/packages/antigravity_cli_sdk/0.5.0).
- [Exqlite low-level API](https://exqlite.hexdocs.pm/Exqlite.Sqlite3.html)
  for open, prepare, bind, step, release and changes.

## 12. Reminders and presentation receipts

A reminder needs exact project, label, due UTC milliseconds and display
zone. Resolve the civil time in a timezone-aware host UI (including DST
ambiguities or nonexistent local times); Jarvis does not guess from "at 4".
The scheduler checks the resolved absolute instant against the wall clock.
The authenticated console retains the durable inbox even if the tray is down.
Example:

```elixir
args = %{"project_id" => "nook", "label" => "Review architecture",
         "due_at_ms" => due_utc_ms, "timezone" => "Pacific/Honolulu"}
{:ok, p} = Jarvis.prepare(jarvis, "rem-1", "reminder.create", 1, args)
# After authenticated confirmation:
{:ok, _} = Jarvis.confirm(jarvis, "rem-1", p.digest)
```

The host polls `Jarvis.outbox/1` from a bounded presentation worker, outside the
state owner, or wires a host-level change notification. The first implementation
is a pull/ack contract, not a global domain event bus. Outbox returns at most
100 undelivered/display-unconfirmed generic events:

```json
{"id":"rem-1","kind":"reminder.ready","label":"Jarvis reminder","delivery":"pending"}
```

After host admission acknowledge `"delivered_to_host"`; after a genuine native
display acknowledgment use `"displayed"`. The runtime does not infer actual
display from transport success. The tray deduplicates by opaque ID and can open
only its fixed authenticated console route. The host must not send labels,
notes, provider text, generated URLs or credentials in this event. If the tray
cannot acknowledge actual display, leave status as delivered-to-host, use
host-side bounded retry/deduplication, and keep the detailed console inbox as
source of truth. At-least-once presentation is not exactly-once display.

## 13. Reliability, lifecycle, security and observability

- The state owner handles cheap admission and deterministic transitions; the
  linked Task.Supervisor bounds external work. SQLite aggregate commit is
  synchronous (short busy timeout); qualify latency on real Windows disks.
- Limit host ingress frame size, queue length, request rate and worker output
  independently. Public facade call timeouts do not cancel messages already
  queued. Reconcile operation IDs rather than blindly retrying effects.
- Pause invalidates all source generations, clears previews and cognitive
  results, and blocks new dispatch. Cancellation stops managed waiters; it
  cannot retract sent data or undo an already completed external effect.
- Storage failure fails closed. Inspect `storage_ok?`, durable flag, job status
  and route descriptions through `snapshot`. Host health and crash UI remains
  independent. Restart reconciliation never revives stale grants.
- `Process.flag(:sensitive, true)` and redacted GenServer status reduce routine
  diagnostics exposure, not malicious same-VM access. Disable/review crash dumps,
  logs, profiling, provider transcripts, proxy logs, swap, backups and exports.
  No raw provider errors are returned through the normal cognitive result path.
- SQLite driver is a native dependency supplied by host; OTP is not a security
  sandbox. Do not run the BEAM or tray as administrator by default. Use process
  tokens/ACLs and contained workers for stronger Windows restrictions. A Job
  Object provides lifecycle/resource containment, not complete authorization.
- Keep native safety controls responsive if BEAM, model, SQLite or network
  stalls. Native pause must independently stop its producer. No new capture or
  cloud fallback should be enabled after a failure without explicit policy.
- Deletion: `delete_record` supports checkpoints/reminders/workflows; removing
  a reminder removes its outbox. `clear_history` removes closed episodes; a
  current interval may later close, so pause first for a full temporal clear.
  `forget_project` requires pause and no in-flight work, removes project content
  and live enrollment, invalidates previews and results, preserves minimal
  deduplication tombstones. Host must also remove the private path mapping.
  No physical media wipe or deletion from already-disclosed cloud data is claimed.

## 14. Tests and integration gates

From source checkout, with the actual toolchain and network access:

```sh
cd apps/jarvis
mix deps.get
mix format
mix compile --warnings-as-errors
mix test
```

Generate and review the app dependency lock after resolution; keep the lock in
source control according to the maintainer policy. Direct versions are explicit;
transitive resolution was not run in the implementation environment. Run
`mix format` before the existing formatting gate. Run source and staged package
checks locally using the commands below.

Tests cover pure replay, gap/lock/stale generation, atomic batch, explicit
engagement, heartbeat expiration, typed input rejection, read-only scan,
checkpoint and reminder consent/dedup, generic outbox and display acknowledgment,
revision-bound recipe execution, simulation, blocked worker/pause, Inference
Mock text and structured results, cloud review and changed projection denial,
local route override refusal, Antigravity refusal, SQLite CAS/restart and
incomplete interval recovery, store failure and the reference Git parser/scan.
The tests are authored, not reported as passed. The fixed Git command's actual
porcelain-v2 NUL output shape was checked in a synthetic local repository.

For a self-contained staged source tree:

```sh
# repository root; destination must not already exist
elixir scripts/stage_hex.exs
cd dist/jarvis
mix deps.get
mix format
mix compile --warnings-as-errors
mix test
mix hex.build
```

Use existing Blitz workspace tasks and Weld verification in `tools/maintainer`
for repository/package maintenance. Do not publish from the sibling-source app
layout. Preserve source/staged formatter paths and verify that the stage
contains the reference scanner and all four core components. Nothing in this
archive changes the installed Nook or publishes a package.

### Windows integration order

1. **Host shell:** add the dependency in `menu-nook/examples/desktop/mix.exs`,
   select private profile path, declare Exqlite/provider dependencies, start the
   instance in NookDesktop's supervisor. Preserve the old diagnostics routes
   and tests. Add authenticated `/jarvis` and explicit local project selection.
2. **Native activity:** dedicated minimized pipe/profile, pairing/handshake,
   session + thresholded activity, independent native pause, heartbeat/gap
   invalidation. Translate to `Jarvis.Host.Activity` and facade, no raw input.
3. **First project loop:** real registered checkout, scan adapter using fixed
   Git invocation, observed focus, private checkpoint and recall; restart both
   processes. Ensure stale focus cannot revive; mark old facts stale.
4. **Local cognition:** configure real Ollama and installed model, qualify local
   endpoint, probe readiness outside UI, compare briefing to visible evidence.
   Interrupt model service mid-request; verify input, recall and pause continue.
   Repeat with llama.cpp after its dependency/profile qualifies.
5. **Action milestone:** resolve a real reminder time, show exact review,
   create durable reminder, restart before due, display actual tray alert and
   acknowledge display. Confirm duplicate requests create one reminder. Save,
   edit, simulate and run a small wrap-up recipe; actual verification remains
   simulation until a reviewed real executor and evidence schema exist.
6. **Cloud opt-in:** qualify exact ASM/Codex lock, executable, account, model,
   completion-only context and absence of checkout/tools. Review exact outbound
   context; denied, changed or unqualified previews must produce no dispatch.
   Verify remote failure has no fallback. Leave Antigravity disabled.
7. **Future extensions:** reliable editor workspace IDs, real authored
   verification recipe with verified evidence, richer explicit goals and
   bounded scheduled workflow revisions. Do not add background model prompting,
   autonomous tool loops or privileged execution as incidental features.

### Acceptance checklist

- Real Windows release starts with Nook, one primary BEAM, no distribution/EPMD.
- Diagnostic dashboard still passes its original tests; private console requires
  pairing and authenticated session/origin/CSRF checks.
- Source stream contains only minimized fields; no raw input, titles, clipboard,
  paths or process identities. Disconnect, lock, idle and pause close focus.
- Private database is ACL-restricted; restart preserves checkpoint/reminder,
  incomplete focus ends at the known boundary, pending effects never replay.
- Real scan obtains only approved branch/counts, rejects unknown enrollment,
  handles timeout and bounded output. Actual host verifier and cleanup qualified.
- Model availability affects only cognitive work. Invalid structured output,
  unexpected tool call, stale context, changed scope and remote denial are safe.
- Actual user consent binds exact preview; same ID dedup, recipe revision changes,
  expiry, denied/paused requests and cancellation never manufacture authority.
- Real tray shows generic event once per deduplicated ID; console retains details;
  transport delivery and actual display acknowledgment remain distinct.
- Queue load, persistence failures, process termination and SDK failures do not
  compromise the independent native control surface.

## 15. Final implementation notes

The principal additions in this revision are the durable state owner and ledger,
closed versioned capability catalog, exact review lifecycle, bounded workflow
interpreter, scheduler/outbox, SQLite adapter, host scan example and Inference
completion binding. The remaining first-product work is chiefly in the separate
Nook repository and real toolchain/provider qualification. The deliberate
constraints are manual-trigger recipes with fully resolved arguments, one
stable typed reference form, pull-based host presentation, one SQLite aggregate
row per private profile, completion-only inference, no arbitrary execution and
no unqualified agent sessions. These reduce initial complexity while retaining
clear expansion seams. No claim of production isolation or successful runtime
verification is made before the acceptance gates above pass.

MIT — Copyright (c) 2026 nshkrdotcom.

## Desktop session review candidate

The portable runtime now exposes `review_history/2`, `review_card/2`,
`review/4-5`, `forget_session/3` and `prepare_review_checkpoint/5`. Session
reduction uses committed observations, anchored monotonic elapsed time, and
bounded additive ledger records. The trusted desktop host admits automatic
reviews from its existing activity poll. A deterministic card requires no
model. The supervised complete-only worker accepts only structured, qualified
local Ollixir or explicit test routes; it validates citations and output shape.
Model prose and optional notes are volatile. Review checkpoint approval binds
the edited text and current review revision, and ordinary job receipts remain
idempotent. Source disconnection and pause invalidate review work. Run the full
Elixir suite and packaged Windows qualification before relying on these paths.

## WM-09 periodic history handoff

Portable Jarvis adds revision-controlled opt-in schedule rows to the existing
SQLite ledger. The runtime timer and ordinary transition boundary check due
projects, without introducing a separate process or effect authority. Admission
and watermark advance are atomic; a matching local route and idle background
slot are required. Pause, route mismatch and disabled settings stop periodic
work, and explicit history removal deletes the schedule. Qualification uses
synthetic clock advancement and real Ollixir/SQLite; it does not establish a
real-time multi-day soak or native host acceptance. See WORLD_MODEL_STATUS.md.


## WM-10 visual boundary handoff

The new selection API is metadata-only and inert. Host code must validate and
minimize the exact selected PNG locally, and present it for review. No grant
is issued to a provider, and no image or visual record enters SQLite. Source
semantic sequence, resource/task revision and monotonic expiry revoke stale
previews, including same-timestamp state changes inside an observation batch.
The optional synthetic probe records local Ollixir results independently of
the pinned Inference text boundary. Actual image transport needs an upstream
Inference contract/adapter change and explicit route qualification; do not
bypass the boundary with encoded text or raw direct runtime requests.


## WM-11 continuity handoff

The maintained projection selects up to two distinct accepted history windows
with incremental cited evidence. Local briefing retains original evidence,
adds an older window only within the optional context budget, and preserves
the existing hard request bound. Identical untouched model questions can be
grouped for display, never for user answers, acquisition, or execution.
Questions enter briefing with complete supporting references or not at all.
Corrections and evidence deletion remove dependent continuity. The source is
ready for host qualification; no multimodal transport or native integration
has been enabled. See WORLD_MODEL_STATUS.md and QUALIFICATION.md.


## WM-12 task resumption handoff

Use `Jarvis.task_resume/3` for a named task's bounded retained evidence and
`world_model/3` for the selected-task continuation packet. Present historical
and current user revisions distinctly; an association to an enrolled resource
is not a live focus or read grant. The task packet and its evidence enter local
briefing atomically within the existing optional budget. No new storage or
execution path. Source qualification pending; the permanent live consumer
and workload both check task resumption and SQLite recovery. No Menu Nook or
runtime visual changes.


## WM-13 task question assistance handoff

Use `Jarvis.task_questions/3` for a task-specific queue independent of the
project page and `world_model/3` for the selected task's queue. Display
explicit user links and original model citations distinctly. A retained
verified receipt is not a current resource revision or a user answer.
Drafts and suggestions still require exact review; do not bind an approval
to a display group or a stale question revision. The permanent local smoke
and synthetic SQLite workload exercise exact question-bound reads and
restart, alongside the original task packet. Source qualification pending.


## WM-14 guarded task-step handoff

Read `Jarvis.task_steps/3` or the selected `world_model/3` packet for advisory
next steps and original evidence. Keep status/prerequisite review, asking a
user, considering an excerpt and considering a read target separate from the
single preparable step kind `review_saved_read`. Use `prepare_task_step/5`
(default operation ID `:auto`) only for that current selected-task step; present
its exact preview and require the ordinary confirmation. The runtime rejects
stale task guards and late results, without changing other trusted read APIs.
Steps are recomputed after restart; previews never survive it. Host execution
pending. No Menu Nook, new storage, dependency or runtime visual changes.


## WM-15 host presentation handoff

Use a serialized `Jarvis.host_frame/2-3` poll for the explicitly displayed
project. On replace, render the new view with its original evidence and
remember the token; on unchanged, retain the matching cached view; on clear
or any error, discard both. Poll with nil after switching scopes or losing
cache. Native pause and transport loss must clear immediately on the host,
without waiting for a server poll. Reject responses from a superseded host
connection; do not persist display caches or use tokens as approval. A saved
read still enters `prepare_task_step/5` and the ordinary exact confirmation
path. No new wire protocol, native UI, or visual inference. The additional
real-clock fixture measures actual timer-driven expiry and two periodic
schedule evaluations on real SQLite and local Ollixir; source pending host
qualification. Multi-day soak and native acceptance remain separate.


## WM-16 presentation consumer handoff

Use `Jarvis.Host.Presentation` in the trusted serialized BEAM-side host
adapter. Bind the actual PID and explicitly consented project, retain the
latest cache only, poll before its lease expires and enforce the monotonic
expiry in the host renderer independently of a pending runtime call. Clear
on any poll/current error, host-local pause or connection loss. `clear/1`
revokes scope; `select/2` requires explicit authorization and starts empty.
Do not forward stale UI selections to a replacement runtime. Map a displayed
review click to `Presentation.prepare/3`; the exact current frame is checked
atomically, then the returned ordinary preview needs a separate deliberate
confirmation. Refresh the view after preparation errors; never replay the
click automatically. The token is not approval, nor a native authentication
credential. The existing locked synthetic consumer exercises this path;
see WORLD_MODEL_STATUS.md for observed qualification. Native IPC, local
revocation, actual UI expiry, real resource mapping and release qualification
remain host-repository work.
