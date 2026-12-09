# Jarvis: continuous world-model loop

**Current cross-repository source: D027 consolidated (D026 included).**

[WORK_MEMORY.md](WORK_MEMORY.md) documents the current connected work agent:
forward and reverse history, cold archive-v3, typed evidence investigation,
resource memory, local questions/citations/corrections, and verification.
The earlier portable WM status below is historical. The latest executed
installed baseline is D025, not D027. D027 is a single cumulative overlay
against D025; use the Menu Nook integrated qualifier after both commits.
No separate setup or new grant is required for the existing enrolled profile.


Current source contract. Qualification and roadmap: [WORLD_MODEL_STATUS.md](WORLD_MODEL_STATUS.md).
The world model is maintained knowledge, not a model's conversation or an
independent database. Native sources remain host-owned; this iteration changes
only the portable Jarvis library.

```mermaid
flowchart LR
  A[Authorized observations] --> B[Deterministic world and ledger]
  B --> C[Maintained project model]
  C --> D[Bounded attention]
  D --> E[Local structured completion]
  E --> F[Validate and reconcile]
  F --> B
  C --> G[Missing-evidence question]
  G --> H[Exact prepare / confirm]
  H --> I[Host read-only scan]
  I --> B
  C --> J[Change feed / recall]
```

## Operating contracts

- `Jarvis.Runtime` remains the serialized owner, existing Task.Supervisor the
  worker boundary, and the existing `Store` the atomic persistence boundary.
  A completed callback reconciles affected read models and attention. No
  provider IO in the runtime process. No new application, process tree or SDK.
- Default read models have per-project semantic revisions (content digests,
  not counters). A coarse dirty key avoids rebuilding on unchanged heartbeats;
  scoped keys prevent unrelated project updates rebuilding other graphs. Live
  evidence time means the last material semantic transition, not liveness.
  Existing source TTL still uses the last admitted sample.
- `world_changes/1,2` is a bounded 128-change feed with runtime-local cursor,
  epoch, current project revision map, and reset indication. If epoch changes
  or the cursor falls outside retained changes, refresh the authorized views.
  It is a polling API, not a native push or durable event log. Default query
  views are maintained; nondefault limits reconstruct on demand.
- Background cognition is disabled by default. A trusted host sets the
  `background_route` startup option or calls `configure_background/2` with a
  configured, qualified, structured local route. `nil` cancels/disables it.
  Explicit test routes require `test_mode: true`. No cloud fallback. Existing
  automatic session review is declined while this route is selected; manual
  review/briefing still works. A host must integrate this setting deliberately.
- A new closed episode of at least one second, with an intact authorized source
  binding and ordinary idle/workspace/task boundary, or a material verified scan,
  can trigger automatic interpretation. Interrupted, gap, lock, pause and
  disconnect boundaries do not trigger episode cognition. Queue cap 32, one
  background worker, one newest queued item per project/purpose, 60-second
  cooldown per project/purpose, 60-second deadline. Coalesced/dropped work
  does not delete the underlying deterministic evidence. Admitted manual work
  has priority over starting new background work. No automatic retries or
  startup backlog replay. Inspect `world_status/1` for current queue and counts.
- The frozen context contains the exact new episode or new material scan and
  optional previous material scan. The model returns bounded `summary` and
  `hypotheses` with request-local references `e1` / `e2`; deterministic validation
  maps them to actual evidence digests. Accepted means schema/citation admitted,
  **not** factually verified. Both summary and hypotheses remain model
  interpretation; no arbitrary predicates, tools, effects or fact promotion.
- Knowledge records include immutable context identity, evidence, route/model,
  lifecycle status and accepted result. Reserve before dispatch; atomically
  settle accepted knowledge; interruption on restart is terminal. Late output
  after binding loss, pause, route switch, or evidence removal cannot settle as
  accepted. Historical scan interpretations need project authority, not a live
  desktop source. Evidence and records have bounded retention (see status).
- Scan status question has a stable project-specific `question_id`, state
  (`open`, `acquiring`, `resolved`, `deferred`), latest correlated job and
  resolution evidence. It is derived from durable scan/job records and current
  freshness. `prepare_world_scan/3` binds that question to the review preview
  and existing dispatcher; confirmation refuses a resolved/in-progress gap.
  Existing `world_scan_proposal/3` remains an inert compatibility API. No
  standing grants yet. A scan only establishes branch and status counts.
- Historical `:brief_world` remains an explicitly named local request. It now
  includes up to three accepted historical interpretations with original
  evidence, labelled unverified. Generic receipt churn and heartbeats do not
  change the cognitive context; relevant knowledge and question changes do.

## Trusted host usage

```elixir
alias Jarvis.Host.Stream

{:ok, jarvis} = Jarvis.start_link(sources: ["desktop"], projects: ["work"])
{:ok, initial} = Jarvis.world_changes(jarvis)
{:ok, stream} = Stream.open(jarvis, "desktop", "work")
{:ok, stream} = Stream.sample(stream, :active)
# After observed activity, host samples idle; no synthetic work claims.
{:ok, _stream} = Stream.sample(stream, :idle)
{:ok, changes} = Jarvis.world_changes(jarvis, initial["cursor"])
{:ok, view} = Jarvis.world_model(jarvis, "work")
```

For a model-enabled instance, configure `routes: [route]` and
`background_route: route.id`, where the local route is qualified and has
`structured?: true` (see application README). The consuming host must install
its provider SDK; the library does not add it to its dependency graph.

```elixir
:ok = Jarvis.configure_background(jarvis, "local-ollama")
status = Jarvis.world_status(jarvis)
{:ok, preview} = Jarvis.prepare_world_scan(jarvis, "work", "scan-1")
# Only after the user approves the exact preview:
{:ok, %{status: :accepted}} = Jarvis.confirm(jarvis, "scan-1", preview.digest)
```

Scan requires a host-owned registered read-only executor. Poll `Jarvis.job/2`
for receipt, then `world_model/2` for the updated question and interpretation.
The old `recall/2`, `world_scan_proposal/3`, explicit cognition and review APIs
remain. For a local briefing use `%Jarvis.Cognition.Request{kind: :brief_world,
id: "brief-1", project_id: "work", route: "local-ollama"}` and
`Jarvis.submit_cognition/2`.

## View and retention

The version-1 JSON-safe envelope retains project, profile-wide ledger revision,
query time, mode, entities, relations, assertions, evidence, episodes,
commitments, receipts, questions, suggestions and truncation. It adds
`semantic_revision`, `interpretations` and `scan_question` (the latter remains
visible even after resolution). The 1–32 query limit applies independently to
history collections, scan history and interpretations. Supporting evidence for
returned interpretations is included even when outside the primary view limit.
`Query.resolve/2` and `Query.timeline/1` resolve original evidence, not model
commentary. The default 16-record projection is a bounded view, not complete
history. Project identity and branch are private. No native paths, keys, raw
input, clipboard, screenshots, audio, note bodies or provider prompts are
included. Model text is untrusted and should be displayed as such.

Schema-1 ledger normalization adds `scan_history` and `world_knowledge`.
Material scan history holds 128 records globally; interpretation records hold
256 globally (oldest terminal first when full). Evidence eviction removes
interpretations that depend on it. This bounds the aggregate independently of
manual job slots; it is not a permanent archive. `clear_history/2` clears
project interpretation and material scan history; current scan facts remain.
`forget_session/3` prunes interpretations of deleted episodes;
`forget_project/2` removes the project's new collections. Pause before deleting
active history. Logical deletion is not forensic erasure or backup deletion.

The initial model still cannot know the actual task or file from coarse activity.
No automated file acquisition, visual/audio observation, general autonomous
planning, arbitrary commands, or model-written facts are implemented.


## Explicit goals, tasks, questions and correction (WM-03)

These trusted host calls add deliberate user assertions; model output cannot
invoke them. The host owns user identity, authority and UI. Each record is
project-scoped, with bounded text, opaque IDs, and an optimistic revision.

```elixir
{:ok, goal} = Jarvis.create_goal(jarvis, "work", "release", "Finish release")
{:ok, task} = Jarvis.create_task(jarvis, "work", "compile", "Compile sources", goal["id"])
{:ok, _} = Jarvis.select_task(jarvis, "work", task["id"])

# Subsequent authorized Stream samples use the explicitly selected context.
# This is not a claim that the task is actually being performed.
{:ok, question} = Jarvis.create_question(jarvis, "work", "tests", "Did tests pass?", task["id"])
{:ok, _} = Jarvis.revise_question(jarvis, "work", question["id"], question["revision"], %{
  "status" => "resolved", "resolution" => "User confirmed the test results"
})
{:ok, _} = Jarvis.revise_task(jarvis, "work", task["id"], task["revision"], %{
  "description" => "Compile sources", "status" => "completed", "progress" => "User confirmed completion"
})
{:ok, intent} = Jarvis.intent(jarvis, "work")
{:ok, recall} = Jarvis.recall(jarvis, "work")
```

- Goal statuses: `active`, `deferred`, `completed`, `abandoned`. Goal edit
  requires exactly `description`, `status`.
- Task statuses: `accepted`, `active`, `blocked`, `deferred`, `completed`,
  `abandoned`. Task edit requires `description`, `status`, `progress` (nil or
  bounded text); goal membership fixed at creation. Only accepted, active or
  blocked tasks selectable. Selection and status are independent; selection
  does not infer progress. `select_task/3` with nil clears it. Completing or
  deferring selected task clears selection. Goals/tasks may be explicitly
  revised again, including reopening; no automatic lifecycle claim.
- Questions: `open`, `resolved`, `deferred`. Revision requires exactly
  `status`, `resolution`; resolved requires user text, otherwise nil. Optional
  task link fixed at creation. The deterministic scan question still uses
  the existing reviewed scan loop. Explicit user questions do not invoke
  tools; WM-04 adds evidence-bound model questions below. General acquisition planning remains pending.
- Changing selected task or changing its task/goal record cuts existing
  active intervals at last observed time, records old frozen `task_context`,
  and waits for a fresh source sample. A task boundary is eligible for the
  existing background interpretation policy, subject to its same minimum
  duration, binding, cooldown, queue and local route rules. No retagging of
  prior activity or manufactured elapsed time. On restart, durable selection
  remains user context while environmental state is unknown until fresh
  binding. Project review sessions are project-level, not task-specific.
- `world_model` has bounded `intent` and evidence/relations reflecting user
  assertions. `intent/2` exposes all bounded project intent rows. `recall`
  adds `continuation`; explicit local `brief_world` receives bounded relevant
  goal/task/question/correction evidence and historical selected context.
  Existing `brief_project` disclosure does not include new task text.
- `correct_interpretation/4` takes a retained accepted interpretation ID and
  user text. `revise_correction/5` takes expected correction revision and text.
  A corrected record appears as `superseded` in the view and is not included
  as active commentary in future world briefings. Original interpretation
  remains historical, not a fact; correction is user-asserted evidence.
- `forget_intent(server, project, collection, id)` accepts `"goals"`,
  `"tasks"`, `"questions"`, requires pause and rejects dependents or selected
  tasks. Deleting task scrubs its frozen context and prunes affected model
  knowledge; `clear_history` leaves independent user intent, `forget_project`
  removes it. Correction records are pruned with the original interpretation.
  These are logical deletion semantics, not guaranteed forensic erasure.
- Storage is additive within schema 1. No new storage engine; old ledgers
  default to empty intent collections. Limits are global: 128 goals, 256
  tasks, 128 questions, 128 corrections. Goal/task/question edits retain the
  latest record; frozen episodes preserve historical selected revisions. No
  general full revision history for unselected user records yet.


## Reviewed resource awareness and model questions (WM-04)

Trusted host API; all paths and private registry resolution stay outside
Jarvis. The caller deliberately enrolls a logical resource and supplies a
non-path label and positive monotonic revision. The host must independently
verify actual resource identity, revision, access and acquisition limits.

```elixir
{:ok, _} = Jarvis.enroll_resource(jarvis, "work", "doc", "document", "Release note", 1)
{:ok, preview} = Jarvis.prepare_resource_read(jarvis, "work", "doc", "read-1")
# Display exact opaque target/revision, resolved label and read/retention policy.
# Only after deliberate approval:
{:ok, %{status: :accepted}} = Jarvis.confirm(jarvis, "read-1", preview.digest)
# Poll Jarvis.job/2 and world_changes/2; accepted != verified completion.
{:ok, view} = Jarvis.world_model(jarvis, "work")
```

The optional host callback is `read_resource(project_id, resource_id,
revision, operation_id, config)` -> `{:ok, %{"revision" => revision,
"text" => excerpt}} | {:error, atom}`. Excerpt <=2048 bytes valid UTF-8;
no arbitrary file discovery, paths, arbitrary ranges or executable commands.
The host must resolve authorization and compare actual revision before and
after its bounded read. Runtime requires the exact approved args, checks
again at result settlement, commits the excerpt and receipt atomically and
schedules existing local interpretation if enabled. A missing excerpt for the
last reported revision is a deterministic question; the read receipt/evidence
resolves it. Duplicate in-flight read of same version is rejected. The read
capability is not available to workflow drafts or model-originated dispatch.
`resources/2` returns metadata and excerpt evidence ID; content is accessible
in the trusted world view and local historical context. No legacy cloud
brief disclosure of content. Runtime does not imply current file focus.

```elixir
{:ok, _} = Jarvis.observe_resource(jarvis, "work", "doc", 2)
# Old evidence and dependent interpretations/questions are invalidated.
{:ok, view} = Jarvis.world_model(jarvis, "work")
# A model_question in view["questions"] has a stable id, revision, and refs.
# After user supplies an answer:
Jarvis.revise_model_question(jarvis, "work", question_id, 0, %{
  "status" => "resolved", "resolution" => "User confirmed the result."
})
```

`revise_model_question/5` also permits `open` or `deferred` with nil
resolution, exact optimistic revision. The answer is user-asserted evidence,
not model authority. It does not execute a tool or trigger recursive cognition.
Questions derive from retained accepted interpretation; correction suppresses
and deletion prunes dependent answers. Actual structured inference uses
context-specific `schema/1`, compact request-local refs, `prompt/1`, and
strict `reconcile/2`. Legacy two-field accepted results remain valid. Model
questions have no permission to execute reads. Cross-context semantic question
deduplication and automatic resolution from new evidence remain future work.

Retention: 128 logical resources per profile, one last-reported revision and
one excerpt per resource; older excerpt is invalidated on newer revision.
`forget_resource/3` requires pause; `clear_history/2` removes excerpts but
keeps enrollment, `forget_project/2` removes registry. A task deletion drops
resource evidence with its frozen task context. No claim of forensic erase.
WM-04 qualified real local Ollixir cognition and reviewed synthetic file
acquisition on the user host. Production host resource adapters remain
unqualified; WM-05 portable host qualification subsequently passed.

## Active resource context, purpose-bound reads and history (WM-05)

The authenticated host can report an enrolled opaque identity and current
revision on the same serialized source binding as coarse activity:

```elixir
{:ok, stream} = Jarvis.Host.Stream.open(jarvis, "desktop", "work")
{:ok, stream} = Jarvis.Host.Stream.sample(stream, :active)
{:ok, stream} = Jarvis.Host.Stream.resource(stream, "doc", 2)
# Explicit clear, or let the resource report expire:
{:ok, _stream} = Jarvis.Host.Stream.resource(stream, nil, nil)
```

Resource reports require active engagement, exact project, valid generation,
sequence and enrolled current revision. A gap invalidates existing focus;
resource reports alone cannot reconstruct lost session/workspace context.
Independent resource freshness expires at the configured source TTL even if
coarse activity is renewed. Repeated reports of the same identity/revision
only renew freshness. Task changes cut focus and require a fresh report.
The host still verifies its mapping to actual foreground resource; Jarvis
neither discovers it nor infers work from the report. `active_resources`
references live reports; `resource_history` references retained material
reports and superseded metadata. Each historical focus freezes selected
user task context. The profile retains at most 128 records of each kind.
Superseded excerpt text and dependent interpretations are still removed.

A host may choose a resource to investigate an explicit open user or model
question. The preview binds the selected resource's revision, question ID,
question revision and identity. For a model question the initial revision
is zero; for a user question it is one. The host displays both question and
resource, including the read and retention policy, before confirmation:

```elixir
{:ok, preview} = Jarvis.prepare_question_read(jarvis, "work", question_id, 0, "doc")
# User explicitly approves this particular read:
{:ok, %{status: :accepted}} = Jarvis.confirm(jarvis, preview.operation_id, preview.digest)
```

No automatic tool selection or dispatch. Confirmation, worker dispatch and
settlement check that the question is still open and unchanged. Admitted
excerpt evidence appears under `acquired_evidence`; this is candidate
support, not an answer or proof of relevance. `last_acquisition` reports
retained job status and the bound revision. A user explicitly resolves or
reopens the question. An already acquired revision is not silently rebound;
new acquisitions require a not-yet-read enrolled revision. Corrected model
questions disappear, deleted user questions lose their job associations, and
superseded excerpts lose their evidence links. Current excerpt support remains
available to other trusted projections until normal invalidation.

Omit the operation ID on resource reads to allocate a durable monotonic ID.
The `wm-read-` namespace is now reserved for runtime-issued reads. Such
previews are still session-bound and expire; issued serials survive restart
and are never reused. Retain up to 128 unpinned terminal managed reads plus
pending/running reads and current excerpt-supporting receipts. Retired IDs
cannot be prepared again or replayed. Explicit caller-supplied operation IDs
remain supported outside the reserved namespace; their existing durable
idempotency and 4096-job ceiling are unchanged.

```elixir
{:ok, history} = Jarvis.history(jarvis, "work", from_ms, until_ms, limit: 32)
```

This query is half-open `[from_ms, until_ms)` using observation timestamps.
It selects retained episodes, scan history, resource focus/revision metadata
and current resource evidence. `matched_retained` and `truncated` describe
the available bounded window, not a complete event log. Consolidation reports
counts, explicit task/resource associations and summed observed source
intervals. Overlapping sources are not deduplicated; sums are neither
elapsed time nor work/progress. Live data, discarded content and unsupported
inferences are not reconstructed. Local briefings and continuation include
bounded consolidated evidence. No extra inference is triggered by focus or
metadata-only observations. Production integration and sustained operation
remain unqualified.

## Task plans and deliberate acquisition (WM-06)

A trusted host can replace a task plan without editing the task itself. Use
revision zero to create and the returned revision for later replacement:

```elixir
{:ok, plan} = Jarvis.revise_task_plan(jarvis, "work", "review", 0, %{
  "prerequisites" => ["prepare"],
  "progress" => nil
})
{:ok, plans} = Jarvis.task_plans(jarvis, "work")
```

Prerequisites are sorted unique task IDs (maximum seven), same project only.
Cycles and stale edits are rejected. `waiting_for`, `readiness`, and
`readiness_evidence_ids` are derived from current explicitly asserted task
statuses. A completed prerequisite is an assertion, not independently verified
work. Readiness is advice, not a scheduler or capability grant. Deleting a
referenced prerequisite requires removing the dependency first.

Set `progress` to `%{"text" => note, "evidence_ids" => sorted_ids}` for an
explicit user progress note; one to four retained task-associated closed
activity episodes, resource focus reports or current reviewed excerpts.
The note is not a proof of completion. Wrong-task, cross-project, unknown and
stale evidence are rejected. A lost reference invalidates the whole note and
increments the plan revision. Legacy `revise_task/5` still records user status
and optional free-form progress; it is independent of this evidence-linked
note. The projection supplies actual referenced evidence, including when the
normal history window would omit it. Local brief contexts retain the selected
plan's support subject to the existing bounded context admission check.

Open user questions with an explicit task can yield inert candidate reads
from retained resource focus reports for that task. This historical association
is only a reason to investigate. It does not establish the answer, current
focus, relevance or permission. The host can save one exact candidate:

```elixir
{:ok, draft} = Jarvis.plan_question_read(jarvis, "work", question_id, 1, "doc", 2)
{:ok, preview} = Jarvis.prepare_planned_read(jarvis, "work", draft["id"])
# Display both the question and resource and the exact preview to the user.
{:ok, %{status: :accepted}} = Jarvis.confirm(jarvis, preview.operation_id, preview.digest)
```

Saving a draft neither allocates a job nor reads any content. `discard_read_plan/3`
removes the inert suggestion, not an independently prepared preview; use
`deny/2` for that preview. Drafts survive restart but are pruned when the
question or resource revision changes, the excerpt is acquired, or history
is cleared. No silent rebinding to a newer revision; no automatic tool dispatch.
The existing confirmation and settlement checks remain authoritative, and
acquired evidence is still not an answer. WM-06 passed host qualification.


## Bounded longitudinal coverage and managed scans (WM-07)

For a reviewed scan, omit the operation ID to use the existing durable
read-only operation namespace:

```elixir
{:ok, preview} = Jarvis.prepare_world_scan(jarvis, "work")
# Present preview.preview; only after deliberate approval:
{:ok, %{status: :accepted}} = Jarvis.confirm(jarvis, preview.operation_id, preview.digest)
```

The managed serial is shared with resource reads and is never reused. Across
both kinds retain at most 128 unpinned terminal jobs, plus pending/running jobs,
current excerpt-supporting receipts and the latest scan attempt per enrolled
project/question. A retired ID cannot be replayed; its receipt and uncertain
scan reconciliation are no longer available. Caller-assigned operation IDs and
mutating/workflow identities are not automatically compacted. No schema version
change or second store is required.

```elixir
{:ok, coverage} = Jarvis.activity_coverage(jarvis, "work", from_ms, until_ms)
```

Unlike `history/4,5`, this query includes retained episodes whose intervals
intersect the half-open UTC window, even if their end is outside it. It clips
the intervals, merges overlapping envelopes, and reports `summed_source_ms`
and `union_ms` overall and by source and explicitly selected task (nil denotes
unselected). Only ordinary closure reasons (idle, session inactive, workspace
changed, task changed) enter totals. Interrupted, disconnected, paused,
reconnected and gap boundaries remain available as evidence but excluded from
coverage. Groups can overlap; do not add their union durations. At most 256
retained episodes are returned, independent of history pagination. The result
is not proof of elapsed work, continuous attention or a complete log. The
existing raw source-duration field is unchanged; recent consolidation also
reports the union of ordinary closed interval envelopes.

The workload script at `scripts/sustained_workload.exs` uses a synthetic clock,
fixture host and real SQLite to exercise 320 reviewed operations, bounded
history, change-feed rollover and restart. It emits latency and storage
measurements, not a claim about actual native or model throughput.


## Evidence-bound historical synthesis (WM-08)

The host can request a local comparison over retained historical records:

```elixir
{:ok, admitted} = Jarvis.request_history_summary(jarvis, "work", from_ms, until_ms)
{:ok, record} = Jarvis.history_summary(jarvis, "work", admitted["id"])
{:ok, records} = Jarvis.history_summaries(jarvis, "work", limit: 16)
```

The half-open range selects by observation timestamp (episode end), not by
interval intersection. Eligible records are ordinary closed activity episodes,
material scans, resource focus/revision reports and current reviewed excerpts.
Interrupted boundaries, mutable live state and prior model prose are excluded.
Select newest fitting records deterministically, from two to six, with at most
6,000 bytes of encoded model input. `window.eligible_at_selection` describes
selection time, not completeness or current retention. The full exact window,
selected evidence and content-bound context ID are frozen in the existing
knowledge ledger; opaque resource identities are included for comparisons.

The host must select an already-qualified local structured background route.
The request requires an idle runtime and empty automatic attention queue; it
returns `:work_in_progress` rather than making a volatile promise. There is a
60-second in-runtime per-project/purpose cooldown for new contexts. A repeated
exact retained context returns the existing record, including failed or
interrupted outcomes; no automatic retry. Insufficient eligible evidence returns
`:insufficient_history_evidence`. The host should poll the returned ID until
terminal; this is not synchronous inference. Pausing, changing the route or
invalidating evidence cancels active work. Restart marks running work interrupted.

Admission uses the existing one supervised background slot, no new tools,
capabilities, permissions or provider. The summary must cite its first supplied
record and at least one other distinct valid reference. Hypotheses and questions
remain tentative; citations establish reference integrity, not semantic truth.
The record is bounded by the existing 256-record knowledge retention policy.
If any selected evidence expires or is removed, prune the summary and dependent
question answers/drafts; a resource revision deletes superseded excerpt text,
not independently retained historical revision metadata. The latest accepted,
uncorrected synthesis is projected separately from recent single-observation
interpretations and is selected for local recall alongside at most two ordinary
interpretations. Host correction supersedes the model commentary. No cloud
briefing expansion or visual capture in this slice. Periodic synthesis is
separately opt-in, as described below.

The portable qualifier `scripts/qualify_portable.sh` runs the previous live
consumer and a new actual local historical-synthesis smoke using only two
synthetic resource revision reports. WM-08 passed actual host qualification.

## Periodic historical synthesis (WM-09)

```elixir
:ok = Jarvis.configure_background(jarvis, "ollama-local")
{:ok, settings} = Jarvis.configure_history_schedule(jarvis, "work", 0, %{
  "interval_ms" => 60_000,
  "lookback_ms" => 600_000
})
{:ok, schedule} = Jarvis.history_schedule(jarvis, "work")
{:ok, _} = Jarvis.configure_history_schedule(jarvis, "work", settings["revision"], nil)
```

Settings are explicit trusted host choices, revision-controlled, and disabled
by default. The interval is 60,000–86,400,000 ms and lookback must be at least
the interval and at most 604,800,000 ms. The first due time is configuration
time plus interval; edits reset the due time but preserve the evaluation
watermark. At most 64 project configurations share the existing ledger. A nil
settings argument disables an existing schedule (including while paused).

At a due time the scheduler needs a running runtime, an enrolled project,
matching selected route ID and model, an empty ordinary attention queue and
an idle worker slot. The timer and ordinary transitions evaluate due schedules;
no new worker, daemon or separate store. The current half-open window is
`[max(0, now - lookback), now)`. Only the newest fitting two to six retained
records can be sent. If insufficient, skip; if none of the selected records
is newly observed since the prior evaluation cutoff, skip. An existing
summary attempt for the exact selected evidence set also prevents automatic
repeat inference, regardless of its status. Explicit synthesis can still
request another exact window under the earlier rules. Late observations with
older timestamps are not replayed automatically. A missed interval is not a
queue of obligations: evaluate once when the slot is available, then set the
next due time from that evaluation. The existing monotonic cooldown also applies.

Advance the cursor and admit the interpretation in one commit, then launch
the same local structured worker. A failed inference consumes that period;
there is no automatic retry. Disable, settings revision, selected route change,
pause or evidence invalidation cancels an in-flight scheduled result. Runtime
recovery marks running interpretation records interrupted; a durable schedule
cannot itself select a route, and only resumes on explicit matching selection
(or matching trusted startup configuration). Clearing history or forgetting the
project removes the schedule. The latest retained summary pointer is pruned
if its evidence or record disappears.

`history_schedule/2` exposes settings and last outcome with a derived state
(`armed`, `paused`, `route_unselected`, `disabled` or `time_exhausted`), and
last retained summary status. `world_status/1` includes enrolled schedule
rows. These are operational metadata, not semantic facts or evidence. The
ordinary world-model projection and context do not treat schedule progress as
user work. No new reads, tool grants, cloud route, or visual capture.


## Selected visual context boundary (WM-10)

A host can prepare `Jarvis.prepare_visual_selection/5` only on a current
active, engaged source bound to an enrolled project. The descriptor is an
exact string-keyed map with `sha256` (lowercase 64-hex), `media_type`
(`image/png`), `width`, `height` (1–2048), and `bytes` (1–2097152). It is a
trusted host report, not proof of valid PNG decoding. The host minimizes and
validates the image locally, displays the exact selection and uses
`Jarvis.Core.WorldModel.VisualSelection.matches_image?/2` on its own bytes.
Do not send bytes or a path to Jarvis. Do not capture automatically.

The owner permits one pending selection per source for 30 seconds. A preview
is content-bound to the descriptor, generation, material source state and
sequence, current task and any current resource revision. Replacement,
source gap/disconnect, idle, lock, task or resource revision change, pause,
expiry and restart invalidate it. The material sequence detects change and
return even within a batch at the same clock value. Unchanged observations
refresh freshness without replacing the preview.

`Jarvis.confirm_visual_selection/4` consumes the matching preview and
returns an inert receipt (`dispatchable: false`); `discard_visual_selection/3`
revokes a pending selection. These calls do not write the ledger, capture or
send an image, grant a capability, or add a visual observation to recall.
They are not a substitute for a future exact outbound-disclosure review.

Inference 0.6.0 is text-only at the message boundary and the Ollixir adapter
encodes only role/content. See the pinned public source:
- https://github.com/nshkrdotcom/inference/blob/v0.6.0/apps/inference/lib/inference/message.ex
- https://github.com/nshkrdotcom/inference/blob/v0.6.0/apps/inference/lib/inference/adapters/ollixir.ex

The separate qualification script probes only generated PNG color panels with
Ollixir in the existing consumer. It may establish a usable local model, not
an approved Jarvis multimodal route. A future release must add explicit image
transport, route qualification, reviewed bounded worker dispatch, cancellation,
raw-image lifetime and evidence-linked validation before admitting any visual
context. No selected visual evidence is durable in WM-10.


## Cross-window continuity (WM-11)

`world_model/3` exposes `continuity_summaries`, an independent bounded view
of accepted, uncorrected historical syntheses. It contains the newest summary
and, if available, the newest older summary from a distinct window adding
at least one cited evidence ID. It is not a chronological archive or a new
source of facts. Original retained evidence supports the projection even if
an included summary lies outside the requested interpretation page.

Local world briefing retains at most three interpretations, preferentially
two distinct history windows plus one recent ordinary interpretation. The
secondary window is optional: if the expanded context exceeds 16 KB, keep
the previous single-summary selection. All original evidence is deduplicated
by ID; the final serialized request retains the existing 24 KB hard limit.
Window overlap does not establish extra observed time or task progress.

`question_groups` is display metadata for visible, untouched open model
questions that have identical text and identical original evidence sets.
The lexicographically first member ID is the representative. The stable
project-scoped group ID is not a question ID and cannot bind an acquisition
or a resolution. Questions with different evidence, user revisions,
acquisition attempts or durable acquisition plans stay separate. Do not
propagate answers across member IDs. Local briefing uses the representative
and `equivalent_question_ids` solely as presentation context. Admit at most
eight complete questions, including their original citations, resolution
and acquired evidence; omit a question if support is missing or would exceed
the 16 KB optional budget. This does not change the durable question inventory.
No new acquisition authority, retention policy, route or storage schema.


## Provenance-aware task resumption (WM-12)

`Jarvis.task_resume(server, project, task_id)` returns `{:ok, packet}` for
an exact task in an enrolled project, or rejects the unknown task/project.
The read-only packet contains `task_evidence_id`, optional `goal_evidence_id`,
`plan` (with prerequisite and progress support), two recent closed episodes,
three distinct associated resources, and three open explicit user questions.
It includes retained counts, truncation flags, and all referenced original
`evidence`. The current user task revision and frozen observation revisions
are separate; matching a resource's last reported revision does not assert
live access. Current excerpts are admitted only when acquired under that task.
Records acquired under other tasks do not become its task-associated evidence.

The packet is recomputed from the bounded authoritative ledger independently
of the ordinary project evidence page. `world_model/3` includes the selected
task's packet (or nil) and resolves its references against its top-level evidence.
This adds no new persistence. Existing retention, correction and forgetting
rules govern source records; no derived packet survives their loss. The
selected task remains explicit, and this query does not reopen or select it.

`Context.compile/1` admits the entire packet with all its original evidence,
before adding general questions, if the 16 KB optional budget permits. The
24 KB hard local briefing limit still applies. The packet is not added to
legacy cloud disclosure fields. Task history does not establish work completed,
readiness is advisory, and open questions carry no acquisition authority.


## Task-scoped question assistance (WM-13)

`Jarvis.task_questions(server, project, task_id)` is an independent,
read-only projection. It selects at most three retained questions, open
before deferred before resolved, and user-established before model-derived
within each status. An explicit user task link is distinct from a model
question for which every original citation has the same frozen task ID.
Mixed-task and unbound model questions are not attributed to a task. Preserve
original task revisions, user resolution and all cited support. Counts and
truncation describe retained records only.

A question displays at most two current inert saved read drafts, two
historical-association suggestions (explicit user questions only), and two
currently retained reviewed candidate excerpts acquired under the same task.
Latest retained job status is advisory history, not a promise of present
access: exact question and resource revisions can be stale. Receipt and
metadata references support that status. Do not expose another task's
acquired excerpt through this packet. Evidence acquisition never resolves
semantic questions without explicit user action. Existing reviewed proposal
and confirmation APIs are the only dispatch authority.

`world_model/3` adds the selected task's `task_questions` packet and its
supporting records. Local briefing attempts to add the complete packet
separately after `task_resume` and before general questions, within the
existing 16 KB optional budget; the 24 KB hard request limit is unchanged.
No new persistence or change to the legacy disclosure contract.


## Advisory task steps and exact saved-read review (WM-14)

`Jarvis.task_steps(server, project, task_id)` returns at most six advisory
steps and original retained support, independently of the ordinary project
page. `world_model/3` includes the selected task's packet. Waiting prerequisites
or user-established inactive/blocked status suppress read-review steps. Ready
tasks distinguish user questions, current candidate excerpts, saved-read
review and historical-association suggestions. Unselected tasks can be
inspected, but cannot prepare a task step read. Candidate evidence is not an
answer; explicit user resolution is still required.

`Jarvis.prepare_task_step(server, project, task_id, step_id, operation_id)`
(default `:auto`) accepts only a current `review_saved_read` step. The trusted
host still presents and confirms the ordinary exact preview. The task guard
binds the frozen user selection, current task/goal and prerequisite plan
state, and saved question/resource plan identity. Confirmation, dispatch and
receipt admission revalidate these bindings. A runtime transition that breaks
the guard revokes a prepared preview or invalidates an in-flight result even
if the selection returns at the same clock value. A read that already started
may have reached its executor; its stale result is not admitted. Restart
restores only derived steps, not authority. Step IDs are content-bound hints,
not authorization tokens. Existing read APIs and the local inference schema
are unchanged. The step surface is not part of the model tool catalog.


## Atomic project presentation (WM-15)

`Jarvis.host_frame(server, project, token \\ nil)` is a pull-only trusted
host interface for the default bounded projection. It checks expiry and
returns the project view and status at one runtime cut, without a separate
change-feed/lookup race. The version-1 envelope includes `project_id`,
`as_of_ms`, `mode`, `storage_ok`, `disposition`, `token` and `view`.

- `replace`: atomically replace the entire previous view and token; use
  the original evidence in that same view for task-step and question display.
- `unchanged`: keep only the matching cached view; no payload is repeated.
  If the host lacks that exact cache, poll with nil. A heartbeat or unrelated
  project update alone does not invalidate the semantic token.
- `clear`: discard view and token. `reason` is `paused`, `unknown_project`
  or `store_unavailable`. Clear on errors, transport failure, scope switch,
  or host-local pause/consent revocation as well. Serialize polls for the
  displayed project and reject late responses from a previous connection.

The token binds project, semantic revision and volatile runtime consent
session. It changes on runtime restart or pause/resume, even if content is
unchanged; it is not an authorization, data-erasure claim or delivery ack.
An unchanged poll does not refresh historical evidence timestamps. The
`world_changes` feed remains available for independent trusted consumers.
The runtime does not own a native UI or guarantee immediate host cache
clearing without host participation. No native transport is added.

The real-clock smoke qualifies timer-driven source expiry, periodic local
summary admission and no-new-evidence suppression over two one-minute
periods, without manual ticks or injected time. These source assertions
are pending host execution; they do not establish long-duration stability.


## Leased host consumption and exact displayed-step review (WM-16)

`Jarvis.Host.Presentation` is an optional serialized in-VM cache adapter,
not another runtime, supervisor or wire protocol. The trusted host pins one
actual local runtime PID, selects one authorized scope and polls it. Example:

```elixir
alias Jarvis.Host.Presentation
{:ok, cache} = Presentation.open(server_pid, "work")
{:ok, :replace, cache} = Presentation.poll(cache)
{:ok, view, expires_at_ms} = Presentation.current(cache)
# Render only this view, with an independent monotonic expiry timer.
# Poll well before expiry; retain only the latest returned cache.
```

The lease defaults to two seconds (100–10000 ms allowed); its deadline is in
BEAM monotonic milliseconds, conservatively based on poll start, not the
wall-clock evidence timestamp. A matching still-fresh unchanged reply may
renew the lease without replacing the view. A missing/expired view requires
replacement. Any `{:clear, reason, cache}` poll result carries an empty cache.
A `current/1` clear result means the host must stop rendering immediately;
`poll/1` discards an expired payload before requesting a replacement. Local
revocation calls `clear/1` (drops scope as well); `select/2` is an explicit
new scope and starts empty. The host must enforce the deadline and clear on
local pause, transport failure or loss of consent even when blocked waiting
for a poll. Bind the native connection lifetime separately, serialize access,
never persist display caches and reject delayed UI events from old bindings.
A dead PID requires explicit re-open, not automatic rebinding by a name.
The lease bounds authorized display duration only in a cooperating host.

`Jarvis.prepare_frame_step(server, project, token, task, step, operation)`
requires the exact current presentation token and a reviewable step from the
selected task in that same frame. `Presentation.prepare(cache, step, operation)`
uses the fresh cached frame. Both default operation to `:auto`. The runtime
refreshes expiry and the current committed projection, checks project/token
and displayed step atomically, then uses the existing guarded review path.
Stale frames require a replacement and fresh user selection; no automatic
retry. Present the returned ordinary exact preview and confirm deliberately
using `Jarvis.confirm/3` only after user consent. Preparation alone does not
run anything. The usual preview expiration, task guard, policy and receipt
checks remain in force; a lost/late prepare reply can at most leave an inert
preview, which must not be automatically confirmed. No new model tools,
filesystem authority, store or native integration are added.
