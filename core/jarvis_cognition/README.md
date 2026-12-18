# jarvis_cognition

The portable library prepares bounded requests for Inference 0.6.2 and validates returned structured data against the authorized evidence packet. The host qualifies routes and owns credentials. A completion does not grant permission or establish a fact.

`Cognition.interpret_context/4` and `Cognition.synthesize/4` serve the retained context and synthesis paths. Route qualification, evidence references, provider capacity and current read/settlement fences remain necessary. The runtime owns durable settlement, restriction and forgetting. Tests use the configured mock route; external model behavior needs separate qualification. There is no implemented audio/vision enrichment route or implicit cloud fallback.

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](../../LICENSE).

The model identity/metadata transport uses the pinned Req client with fixed loopback destination and bounded response accumulation. A configured route is not a live model qualification.
