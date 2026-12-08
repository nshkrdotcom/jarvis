# World-model-first Jarvis

**Design and first source slice | 2026-12-07 | schema 1 | unreleased**

Jarvis maintains a small, inspectable model of the user's explicitly enrolled
work. A model completion is a consumer of evidence, not a replacement for the
world model or a grant of execution authority. Elixir/OTP is the runtime
substrate, not the domain architecture.

## Architecture

```mermaid
flowchart LR
  A[Consented host observations] --> B[Canonical admission]
  B --> C[Deterministic source reducer]
  C --> D[Committed ledger]
  C --> E[Live source state]
  D --> F[Project world model]
  E --> F
  F --> G[Evidence query and temporal policy]
  G --> H[Bounded local interpretation]
  H -. unverified commentary or hypothesis .-> I[Host review]
  G --> J[Inert capability proposal]
  J --> I
  I --> K[Existing prepare and confirm gate]
  K --> L[Reviewed capability executor]
  L --> D
```

The loop is observation, grounding, interpretation, proposal, approval,
execution, receipt, and re-observation. No provider is invoked on the ingress
path. The host owns native transport, explicit capture consent, authenticated
UI, project registry, private paths, and actual native display evidence.

## Source organization

The existing poncho component layout is unchanged. All new modules compile
into the same `:jarvis` application; there is no new application or daemon.

| Boundary | Implementation |
| --- | --- |
| Observation admission | `Jarvis.Observation`, `Jarvis.Host.Activity`, `Jarvis.Host.Stream`, existing policy |
| Session and temporal reduction | `Jarvis.Core.World`, `Jarvis.Core.Review`, `Jarvis.Core.Ledger` |
| Persistence | Existing `Jarvis.Store`, `Memory`, `SQLite`; no new schema or database |
| Project read model | `Jarvis.Core.WorldModel` |
| Evidence identity | `WorldModel.Evidence` |
| Entities, assertions and relations | `WorldModel.Graph` |
| Freshness and bounded history | `WorldModel.Temporal` |
| Evidence and timeline queries | `WorldModel.Query` |
| Unverified candidate contract | `WorldModel.Interpretation` |
| Missing-evidence questions and reviewed scan proposal | `WorldModel.Assistance` |
| Bounded historical context | `WorldModel.Context` |
| Local-only briefing | Existing `Jarvis.Cognition` worker, new `:brief_world` request |
| Effects and receipts | Existing `Jarvis.Proposal`, capability catalog, runtime prepare/confirm, ledger and outbox |

The first read model is rebuilt from already committed data on demand. There
is no competing graph store, duplicated event log, second writer, background
agent scheduler, or separate source of truth. The durable ledger remains the
system of record; live source state is volatile. This is not yet an append-only
observation ledger or a complete historical knowledge graph. Retained episodes
and reviews are semantic records, and only the latest project scan is retained.

## Public first slice

```elixir
alias Jarvis.Host.Stream
alias Jarvis.Core.WorldModel.Query

{:ok, jarvis} = Jarvis.start_link(sources: ["desktop"], projects: ["work"])
{:ok, binding} = Stream.open(jarvis, "desktop", "work")
{:ok, binding} = Stream.sample(binding, :active)
{:ok, view} = Jarvis.world_model(jarvis, "work", limit: 16)
{:ok, _binding} = Stream.sample(binding, :idle)
{:ok, history} = Jarvis.world_model(jarvis, "work")
Query.timeline(history)
```

`world_model/2,3` checks enrollment, expires lost sources and returns a
consistent view from one serialized state owner. Expiration can close an
interval and commit its last recorded boundary before the reply. A failed
store returns `:store_unavailable`. A paused profile may read retained records,
not claim live focus or dispatch effects. This is a private trusted-host API,
not a wire endpoint. Existing `recall/2`, history, reviews and host contracts
retain their old shapes.

### Version 1 JSON-safe view

- `version`, `project_id`, `ledger_revision`, `as_of_ms`, `mode`: envelope.
  The ledger revision is profile-wide, not a revision of this project alone.
- `entities`: opaque, project-scoped identities for the project, sources,
  episodes, closed reviews, checkpoints, reminders, and settled operations.
- `evidence`: minimized records with `id`, `kind`, `project_id`, `record_id`,
  `observed_at_ms`, and allowlisted `data`. IDs are deterministic content
  digests, not signatures or authentication. Identical content can have the
  same digest across profiles. Only use a view in its authorized host profile.
- `assertions`: `subject_id`, `predicate`, `value`, `basis`, `freshness`,
  `evidence_ids`, `id`. Basis is `observed`, `recorded`, `derived`, or `unknown`;
  freshness is `current`, `stale`, `historical`, or `unknown`. A current scan
  means recorded within the freshness window, not a guarantee the files have
  not changed. An unknown assertion is not negative evidence.
- `relations`: typed `from_id`/`to_id` links and evidence references.
- `episodes`, `commitments`, `receipts`: lists of evidence IDs. Resolve from
  the same view. Use `Query.timeline/1` for chronological order.
- `questions`: explicit gaps (task/file identity, and missing/stale scan).
- `suggestions`: candidate capability metadata, never dispatch or availability.
- `truncated`: per-collection indication that retained records were omitted.

`limit` is an integer 1–32, default 16, applied independently to closed
activity episodes, closed review sessions, checkpoints, reminders and settled
receipts. Unknown options are rejected. The source cap remains 32. At most 194
unique evidence rows can be returned (enrollment, scan, 32 live rows, and five
collections of 32). Records are selected by their retained timestamp with
stable ID tie-break; reminders by creation time. Their latest status time is
used on the timeline. There is no claim of completeness beyond retention or
truncation. Graph edges, assertions and references resolve inside the view.

Live focus means a coarse recent-input interval within an explicitly pinned
project, never proof of actual work, foreground window, task, file or intent.
No qualifying observation means `unknown`; explicit non-engagement in the
available pinned samples can mean `not_observed`, not that the user did no
work. Pause, source loss and restart invalidate live observations. Scan
freshness uses the existing five-minute policy, restart stale flag and a
conservative check for future timestamps after a clock change. Historical
records may describe an incomplete boundary. A receipt describes a recorded
operation outcome, not proof of a separate external effect. Transport-only
notification receipt is not display.

Checkpoint text, reminder labels, raw input, native generations, paths,
credentials, clipboard, screenshots and model outputs are not projected.
The enrolled ID and scan branch are still private project data. Hosts must not
expose the projection on the legacy dashboard or an unauthenticated endpoint.
Existing authorized APIs provide reviewed note content separately. Pause before
clearing active history; use the existing `clear_history/2`, `forget_session/3`
and `forget_project/2` deletion contracts. No extra graph copy is retained.
Existing job receipts and tombstones remain subject to the ledger's retention
policy; this is logical deletion, not forensic disk erasure. Drop cached host
views on deletion or scope change.

### Reviewed evidence acquisition

When a scan is missing or stale, ask for a read-only capability candidate:

```elixir
{:ok, proposal} = Jarvis.world_scan_proposal(jarvis, "work", "scan-1")
{:ok, preview} = Jarvis.prepare_proposal(jarvis, proposal)
# Present preview.preview to the authenticated user. Only after approval:
{:ok, %{status: :accepted}} = Jarvis.confirm(jarvis, "scan-1", preview.digest)
# Poll Jarvis.job/2; on verified completion refresh world_model/2.
```

This requires an enrolled project, running store, enabled scan capability and
configured host scanner. It never calls `Jarvis.scan/3` automatically, even
when the legacy host permits explicit scans without separate preview. No file
path or shell command is generated. A stale proposal is an inert suggestion;
`prepare_proposal` and `confirm` still independently check existing policy and
bind exact arguments. The host may refresh suggestions before presenting one.

### Local model interpretation

With a qualified local route configured at startup (see the app README), the
host explicitly chooses a route/model:

```elixir
alias Jarvis.Cognition.Request

request = %Request{
  id: "world-brief-1",
  project_id: "work",
  kind: :brief_world,
  route: "local-ollama"
}
{:ok, %{status: :accepted}} = Jarvis.submit_cognition(jarvis, request)
# Poll Jarvis.job/2; its transient result includes world_evidence_ids.
```

This new request requires a named local route, or a deliberately configured
`test_mode` route. No cloud preview, default-route fallback, custom field
selection, model tool calls, or raw sensor data. The context contains at most
one latest retained record each of enrollment, scan, closed activity episode,
closed review, checkpoint metadata, reminder metadata, plus scan freshness
and gaps. It excludes live heartbeat data, generic operation receipts, global
ledger revision, and query time, so reserving a job does not invalidate its
own context. A changed selected record/freshness invalidates approval and
completion; receipt-only churn does not. The existing bounded task supervisor,
deadline, locality enforcement, cancellation, and result cache are reused.

The model is asked to cite evidence IDs, but text is unverified commentary;
the returned input-reference list does not establish sentence-level citation
correctness. The pure `Interpretation.hypothesis/2` contract is a future
structured-candidate seam: exact keys `statement` (1–1024 bytes) and
`evidence_ids` (1–8 distinct resolvable IDs). Its result is marked `unverified`.
Reference membership is not truth, trust, or authorization. No hypothesis is
persisted or wired into automatic inference in this slice.

## Incremental roadmap (not implemented)

1. Qualify this source on the supported BEAM toolchain and the real Nook host.
   Measure query latency, bounded worker utilization, database write rate and
   memory before introducing caches, queues, or additional OTP processes.
2. Host-owned explicit file/project enrollment and read-only evidence tools.
   New typed evidence must define scope, provenance, retention and invalidation;
   no arbitrary path access or file contents inferred from input counts.
3. Add independently opted-in, visibly controlled, minimized visual context.
   Keep raw material outside durable records, bound local processing, require
   explicit source/capability policy and privacy review before any ingestion.
4. Extend structured entity identity, relation resolution, uncertainty and
   conflict handling only as new validated evidence exists. Add reversible,
   reviewed promotion of candidate facts; never promote free-text summaries.
5. Add similarly scoped IDE/browser or audio adapters as separate contracts.
   Do not add new sensors by expanding the existing coarse wire allowlist.

The purpose is continuity of understanding, not unrestricted autonomous
computer control. The project model must remain useful without a running LLM.

## Qualification

See [QUALIFICATION.md](QUALIFICATION.md) for exact environment blockers,
source delivery baseline and next commands. No native integration changes are
included; Menu Nook was not supplied for this revision.
