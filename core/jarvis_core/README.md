# jarvis_core

Deterministic, platform-neutral reducers and policies. `World` owns source
sessions, pins and observed-focus intervals. `Ledger` owns JSON-safe durable
records, atomic logical transitions, idempotency and restart recovery.
`Workflow` validates bounded linear recipes and resolves stable project
references before authorization. No clock reads, IO, provider SDKs, OS APIs,
processes or implicit execution authority. All time and input are explicit.

Compiled into `apps/jarvis`; not an independently published application.

`WorldModel` builds a bounded read-side graph from the committed ledger and
live source reducer. Its `Evidence`, `Graph`, `Temporal`, `Query`, `Context`,
`Interpretation` and `Assistance` modules own pure evidence identities, temporal
views, local context compilation and inert candidates. No new writer or model
fact admission path is introduced.

`WorldModel.Knowledge` owns bounded material scan history, frozen evidence
contexts, retained interpretation records and their recovery/retention rules.
`WorldModel.Interpretation` validates schema and citations; model prose remains
separate from deterministic assertions. Scan questions are derived from
committed evidence and reviewed operation metadata. All domain logic is pure.

`WorldModel.Intent` reduces bounded user-established goals, tasks, questions
and corrections; selected context is frozen into observed episodes by the
runtime. No model-written task completion or execution authority.

`WorldModel.Resources` owns bounded logical resource metadata, reviewed excerpt
evidence and revision invalidation. `Knowledge` retains model questions and
user answer revisions. Neither resolves paths, calls a model, or executes IO.

`ResourceHistory`, `Acquisition` and `History` add bounded material metadata,
question-bound read evidence and deterministic retained-window consolidation.
Managed read serials and retention live in the existing ledger.
