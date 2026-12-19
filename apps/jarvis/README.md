# Jarvis library

The public in-VM API is defined in `lib/jarvis.ex`. Hosts explicitly start the profile authority, register their authority and source sessions, delegate and open sources, reserve bounded admission credit and commit evidence through the Journal. Query APIs include collection, timeline, corpus, current work, task correction, authorized lexical evidence search and explicitly permitted synthesis.

`Jarvis.request_owner/4` exposes the existing owner-query operation set with OTP request IDs for asynchronous host replies, without exposing the Gate message protocol. Starting a profile requires a current Journal; there is no memory-only admission mode. Stop closes authority immediately, and completion/deadline events track outstanding storage and intake work until it drains.

Package contract 0.4.0 (Journal, evidence and receipt format 2) does not expose an audio or visual enrichment path. The workstation evidence family consists of `process.events` and `filesystem.events`. Hosts translate their acquisition sources into these representations. Evidence search requires explicit indexing and answering authorization plus live display/read authority. Indexing happens at admission; previously unindexed observations are not automatically searchable after a permission change. Browsing retained authorized metadata does not require indexing. Interpretation and model disclosure are independent grants. From the repository root, the focused standalone boundary check is `mix test --project apps/jarvis test/workstation_test.exs`.

Use the paired Menu Nook host for the workstation recorder. The library does not install OS collectors. See the root README and current implementation source for the architecture. No former checkout store or World/Ledger API is supported.
