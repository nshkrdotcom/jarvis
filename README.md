# Jarvis

Elixir library for authorized evidence, context, tasks, cognition and recall. Loading the library starts no profile or model service. The Menu Nook desktop is the current workstation host.

## Current architecture

The existing Mix workspace composes `jarvis_contracts`, `jarvis_core`, `jarvis_runtime` and `jarvis_cognition` into the library application. ProfileGate is the authority; Intake and Journal record typed evidence and gaps using bounded admission and transactional receipts. WorkingContext and CognitiveProposal supply the current functional cognitive path; WorkQueue and the configured model and memory providers execute that path. The removed World/Ledger/Store architecture is not a supported alternate runtime.

The host controls collection and enrollment. Current host integration changes require paired compilation and feature qualification. No existing recorder data migration is provided.

## Developer checks

Run `mix format` and `mix quality` from the repository root. Quality compiles the test environment once; the actual package/release build compiles production once. Live and slow qualifications are opt-in. See `AGENTS.md` for repository conventions.
