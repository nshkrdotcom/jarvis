# jarvis_core

Deterministic, platform-neutral reducers and policies. `World` owns source
sessions, pins and observed-focus intervals. `Ledger` owns JSON-safe durable
records, atomic logical transitions, idempotency and restart recovery.
`Workflow` validates bounded linear recipes and resolves stable project
references before authorization. No clock reads, IO, provider SDKs, OS APIs,
processes or implicit execution authority. All time and input are explicit.

Compiled into `apps/jarvis`; not an independently published application.
