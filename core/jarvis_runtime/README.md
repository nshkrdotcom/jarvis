# jarvis_runtime

The functional-core / imperative-shell boundary. A host-supervised GenServer owns one Jarvis instance, its in-memory world and generation lifecycle. It supplies clock and entropy, serializes updates, and returns controlled projections.

Depends on `jarvis_contracts` and `jarvis_core`. No automatic background activity, external process launch, durable storage or network I/O.
