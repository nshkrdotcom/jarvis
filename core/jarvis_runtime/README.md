# jarvis_runtime

`Jarvis.start_link/1` starts the explicitly hosted `Jarvis.ProfileGate`. Loading the library starts no profile. The host owns process lifecycle, authentication, operating-system access and source enrollment. The gate controls registered principals, source leases, bounded admission credit and collection epochs.

`Jarvis.Journal` uses a profile-local Ecto repository for durable originals, gaps, receipts, restart, task revisions and evidence queries. Profile creation and reopening are separate operations. Admission is journal-backed; there is no RAM-only observation route. Configured cognitive work is fenced by retained evidence and authorization.

See the [public API](../../apps/jarvis/lib/jarvis.ex), [standalone boundary test](../../apps/jarvis/test/workstation_test.exs) and [journal tests](../../apps/jarvis/test/journal_test.exs).

## License

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](../../LICENSE).

Current contract 0.4.0 uses Journal, evidence and receipt format 2. The owner measurement is a direct authorized read of retained canonical observations. With no enabled interpretation route, recorder-only operation schedules no cognitive discovery or extraction jobs. When a route is explicitly enabled, durable interpretation demand advances only for newly retained originals with the required grants. Indexed lexical search requires both index and answer purposes and current read authority; indexing occurs at admission and does not backfill earlier evidence. Model synthesis also requires an authorized interpretation route.
