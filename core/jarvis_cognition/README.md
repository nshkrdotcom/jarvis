# jarvis_cognition

This component prepares requests for Inference 0.6.2, limits the evidence each request can include and checks the reply. The host installs provider SDKs, qualifies deployments and manages credentials. The runtime decides whether to retain a result. A reply cannot grant permission to act.

## Route selection

Local requests require a qualified loopback endpoint and `require_local: true`. Cloud Codex requires explicit field selection, approval of the exact preview and verified completion-only support. Antigravity is unavailable. Tests can use the Inference mock adapter.

## Activity Lab

`LabRequest` prepares the local model request for an experimental timeline. The core checks citations against the frozen evidence. See the [request tests](../../apps/jarvis/test/lab_request_test.exs) for model limits and response handling.

## Standalone project requests

`:brief_world` requires an explicit configured local route (or an explicitly
enabled test route). The bounded historical evidence context has no live input,
note bodies or generic receipts. Cloud preview is denied for this request.
Completion remains transient commentary; evidence input references do not
establish semantic truth or authorize actions.

Automatic episode/scan interpretation is a separate structured local-only
completion path (`Cognition.interpret/2`). Its evidence-bound summaries and
hypotheses can be durably retained by the runtime, never as verified facts.
Explicit world briefings include a bounded selection of those records and
original supporting evidence.

Local historical briefs also include bounded resource history, selected
question-linked candidate evidence and deterministic consolidation. Resource
excerpt interpretation uses the same structured path. The host reviews candidates before taking action. Metadata-only observations do not trigger it.

## License

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](../../LICENSE).
