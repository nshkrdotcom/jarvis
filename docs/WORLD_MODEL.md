# Jarvis: continuous world-model loop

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
The fixture integration scenario uses real file and SQLite I/O plus mock
model; native host resource adapters and real local inference are unqualified.
