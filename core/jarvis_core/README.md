# jarvis_core

This component computes state from explicit inputs. Callers supply the clock, observations and prior state. These functions run without processes, file access, provider SDKs or operating system calls. The [Jarvis library](../../apps/jarvis) compiles them into the same application as the runtime.

## Timeline evidence

`SourceItem` checks source representations and rules. `ActivityLab` reduces experimental timelines into bounded evidence packets. It tracks gaps and checks whether the cited observations support each proposed claim. The [lab tests](../../apps/jarvis/test/activity_lab_test.exs) cover the distinction between an attempt and a recorded result.

## Standalone projects

`World` tracks source sessions, pins and observed focus. `Ledger` applies atomic changes to JSON-safe records and handles repeat submissions and restart recovery. `Workflow` validates bounded linear recipes and resolves project references before authorization.

### Reading the world model

`WorldModel` builds a bounded read-side graph from the committed ledger and
live source reducer. Its `Evidence`, `Graph`, `Temporal`, `Query`, `Context`,
`Interpretation` and `Assistance` modules own pure evidence identities, temporal
views, local context compilation and inert candidates. Reading the graph leaves the ledger unchanged.

`WorldModel.Knowledge` owns bounded material scan history, frozen evidence
contexts, retained interpretation records and their recovery/retention rules.
`WorldModel.Interpretation` validates schema and citations; model prose remains
separate from deterministic assertions. Scan questions are derived from
committed evidence and reviewed operation metadata.

`WorldModel.Intent` reduces bounded user-established goals, tasks, questions
and corrections; selected context is frozen into observed episodes by the
runtime. No model-written task completion or execution authority.

`WorldModel.Resources` owns bounded logical resource metadata, reviewed excerpt
evidence and revision invalidation. `Knowledge` retains model questions and
user answer revisions. Neither resolves paths, calls a model, or executes IO.

`ResourceHistory`, `Acquisition` and `History` add bounded material metadata,
question-bound read evidence and deterministic retained-window consolidation.
Managed read serials and retention live in the existing ledger.

## License

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](../../LICENSE).
