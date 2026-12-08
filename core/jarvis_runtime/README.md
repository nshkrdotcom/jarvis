# jarvis_runtime

One explicit state owner per profile and one linked bounded Task.Supervisor.
The runtime coordinates source freshness, durable records, reviewed operation
previews, linear workflow execution, worker deadlines, cognitive settlement,
reminders and generic presentation outbox delivery. All commits go through
`Jarvis.Store`, with an in-memory test store and an optional Exqlite-backed
SQLite implementation. The runtime denies new effects on storage failure.

The application starts no profile automatically. Native transport and UI
belong to the consuming host. OTP process separation is not OS isolation.

The explicit instance facade serves `world_model/2,3` and
`world_scan_proposal/3`. The read model is built from the same state owner and
ledger; source freshness is checked before the public query. The new local
world briefing uses the existing bounded cognition workers and revalidation.
