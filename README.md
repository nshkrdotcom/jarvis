# Jarvis

Elixir library for authorized evidence, context, tasks, cognition and recall. Loading the library starts no profile or model service. The Menu Nook desktop is the current workstation host.

## Current architecture

The existing Mix workspace composes `jarvis_contracts`, `jarvis_core`, `jarvis_runtime` and `jarvis_cognition` into the library application. ProfileGate is the authority; Intake and Journal record typed evidence and gaps using bounded admission and transactional receipts. WorkingContext and CognitiveProposal supply the current functional cognitive path; Measurement is an authorized read of retained originals. WorkQueue is started only for an explicitly granted configured interpretation route. The removed World/Ledger/Store architecture is not a supported alternate runtime.

The host controls collection and enrollment. Current host integration changes require paired compilation and feature qualification. No existing recorder data migration is provided.

## Host boundary

The supported in-VM authority surface is `Jarvis` (registration, source lease,
intake/admission, receipts, owner reads, corrections and asynchronous owner
requests). The portable storage surface used by an exclusively locked host is
`Jarvis.Journal.Database` (create/open/close, non-creating inspection, backup,
protect/seal and unpublished restore job reset), `Jarvis.Journal` (settings
selection and activation), `Jarvis.Journal.Budget` (reserve and status),
`Jarvis.Journal.Restriction` (preview/commit/committed?) and
`Jarvis.Journal.Recovery` (state/losses/restore). `Journal.Corpus.jsonl` is the
serializer for an already authorized page. Hosts must not access internal SQL,
Repo or private Gate messages. The host supplies protected OS locking, paths,
credentials, profile ownership, enrollment and publication. Jarvis owns current
schema and transaction semantics. The current admission contract uses typed
`EvidenceIdentity`, `SourceItem`, and `RetainedReceipt`; a delivery position
is not occurrence identity. Descriptors express the supported purposes and
source resource rule; grants may further restrict them, never add permission.

## Developer checks

Run `mix format` and `mix quality` from the repository root. Quality compiles the test environment once; the actual package/release build compiles production once. Live and slow qualifications are opt-in. See `AGENTS.md` for repository conventions.
