# Changelog

## Unreleased

- Prioritize pending tray intents over transport-only receipts and make
  repeated notification acknowledgments idempotent.

- Add project recall, observed focus and source heartbeat recovery.
- Introduce atomic SQLite persistence, operation deduplication, receipts and
  durable reminders with a generic presentation outbox.
- Implement reviewed capability dispatch, linear recipe revisions, simulation
  and fail-closed cancellation/recovery.
- Integrate Inference 0.6.0 with bounded local completion, explicit cloud
  review, and independently validated structured drafts.
- Add host-side Git scan example, contract tests and desktop integration handoff.
