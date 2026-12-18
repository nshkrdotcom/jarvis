# Jarvis library

The public in-VM API is defined in `lib/jarvis.ex`. Hosts explicitly start the profile authority, register their authority and source sessions, delegate and open sources, reserve bounded admission credit and commit evidence through the Journal. Query APIs include collection, timeline, corpus, current work, task correction, answers and memory selection.

`Jarvis.request_owner/4` exposes the existing owner-query operation set with OTP request IDs for asynchronous host replies, without exposing the Gate message protocol. Starting a profile requires a current Journal; there is no memory-only admission mode. Stop closes authority immediately, and completion/deadline events track outstanding storage and intake work until it drains.

Package contract 0.3.0 does not expose an audio or visual enrichment path. The workstation evidence family consists of `process.events` and `filesystem.events`. Hosts translate their acquisition sources into these representations. From the repository root, the focused standalone boundary check is `mix test --project apps/jarvis test/workstation_test.exs`.

Use the paired Menu Nook host for the workstation recorder. The library does not install OS collectors. See the root README and current implementation source for the architecture. No former checkout store or World/Ledger API is supported.
