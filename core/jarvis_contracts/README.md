# jarvis_contracts

These modules define what crosses the boundary between Jarvis and a trusted host. They compile into the [Jarvis library](../../apps/jarvis).

## Journal records

`Jarvis.Contracts.EvidenceIdentity` describes an observation, its origin, timing and representation. Its `Gap` record lets a reader report missing coverage. `RetainedReceipt` describes what the journal accepted. See the [journal tests](../../apps/jarvis/test/journal_test.exs) for examples of source revisions and admission.

## Host responsibilities

The host authenticates peers, resolves private paths and checks access to each requested version. Jarvis works with opaque identifiers and bounded data. The contracts cover observations, commands, episodes, capabilities, proposals and receipts.

- `Jarvis.Host.Activity` builds ordered initial snapshots and heartbeats.
- A resource observation identifies the enrolled project, resource and revision on a current source binding.
- `Jarvis.Host.Executor` supports reviewed project scans and an optional callback for bounded UTF-8 excerpts.

The host still needs transport authentication and operating system isolation.

## License

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](../../LICENSE).
