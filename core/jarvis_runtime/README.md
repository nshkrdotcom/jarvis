# jarvis_runtime

`Jarvis.start_link/1` starts the explicitly hosted `Jarvis.ProfileGate`. Loading the library starts no profile. The host owns process lifecycle, authentication, operating-system access and source enrollment. The gate controls registered principals, source leases, bounded admission credit and collection epochs.

`Jarvis.Journal` uses a profile-local Ecto repository for durable originals, gaps, receipts, restart, task revisions and evidence queries. Profile creation and reopening are separate operations. Admission is journal-backed; there is no RAM-only observation route. Configured cognitive work is fenced by retained evidence and authorization.

See the [public API](../../apps/jarvis/lib/jarvis.ex), [standalone boundary test](../../apps/jarvis/test/workstation_test.exs) and [journal tests](../../apps/jarvis/test/journal_test.exs).

## License

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](../../LICENSE).

The extract frontier advances only for a newly retained original with an explicit extract grant. With no enabled interpretation route, discovery materializes the measured owner observation without episode revisions, excluded interpretation units or a cognition queue. A durable frontier check repairs missed notifications instead of unconditionally running empty discovery.
