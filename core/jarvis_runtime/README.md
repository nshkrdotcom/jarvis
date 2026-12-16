# jarvis_runtime

`Jarvis.start_link/1` selects a runtime from the shape of its argument. The host starts each profile explicitly and supplies transport, authentication and UI. OTP supervision isolates process failures within the VM. The host owns OS access controls.

## Paired journal

A map with `:owner` starts `Jarvis.ProfileGate`. The gate controls the active host session and source leases. `Jarvis.Journal` uses a profile-local Ecto repository for admission, retention, recovery, task revisions and evidence queries. Creating a profile and reopening it are separate operations. See the [gate tests](../../apps/jarvis/test/profile_gate_test.exs) and [journal tests](../../apps/jarvis/test/journal_test.exs).

## Standalone runtime

A keyword list starts `Jarvis.Runtime`. One process owns the profile and a linked `Task.Supervisor` bounds external work. The owner checks source freshness, prepares reviews, runs authorized workflows and handles deadlines, reminders and delivery through the outbox. It commits through `Jarvis.Store` using volatile memory or SQLite. Storage failure blocks new effects.

### Project views and background work

The explicit instance facade serves `world_model/2,3` and
`world_scan_proposal/3`. The read model is built from the same state owner and
ledger; source freshness is checked before the public query. The local
world briefing uses the existing bounded cognition workers and revalidation.

The runtime maintains default project projections and a bounded material
change feed. An explicitly selected structured local background route enables
one supervised interpretation at a time, with per-project/purpose cooldown,
coalescing and a bounded queue. Durable knowledge is committed before exposure;
source/route revocation cancels pending and in-flight automatic work. See the [world model](../../docs/WORLD_MODEL.md) and [status notes](../../docs/WORLD_MODEL_STATUS.md).

Source-bound resource observations and independent TTL use the same source
generation and sequence checks. Question-linked reads revalidate at approval,
dispatch and settlement. Runtime-managed read IDs are committed before preview
exposure and never reused; only eligible terminal jobs are retired.

## License

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](../../LICENSE).
