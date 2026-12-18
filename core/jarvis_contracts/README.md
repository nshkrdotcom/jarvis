# jarvis_contracts

These portable modules compile into the [Jarvis library](../../apps/jarvis). `EvidenceIdentity` defines retained observation identity and gaps; `RetainedReceipt` defines committed source admission results. `Canonical` and `ProfileLimits` define canonical encoding and bounded profile policy. The journal tests exercise source revisions, exact replay and admission.

The host authenticates peers and resolves enrolled OS sources. Jarvis authorizes bounded evidence through ProfileGate and retains originals, receipts and derived records in its Journal. Opaque identifiers and evidence metadata do not grant filesystem or execution authority. OS isolation and transport authentication remain host responsibilities.

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](../../LICENSE).
