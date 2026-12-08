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
  binding and ordinary idle/workspace boundary, or a material verified scan,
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
