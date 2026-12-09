# Consolidated authorized work memory (D027)

## Status and scope

Source delivery integrating D026 plus D027. Last executed installed baseline
is D025. The integrated Elixir, native Windows, release, model and login
startup behavior has not yet been qualified. See QUALIFICATION.md and the
H031 handoff for exact gates. No new dependencies or external inference.

## Ownership and authorization

The existing Runtime is the single writer and authority owner. Host checkout
source registration is bound to its configuring process and generation.
Revocation, global pause, project forgetting and route changes fence admission
and cancel affected workers and answer access. The private console preserves
loopback, browser-session, origin and CSRF checks. Session-free qualification
reports contain only the existing authorized work projection. Questions and
model output are data; they cannot specify filesystem locators, execute
commands, alter authorization, or impersonate verification.

## Acquisition and durable position

- Live frontier and partial pages commit with their evidence. Backfill repairs
  retained gaps and defers off-current-chain revisions without deleting them.
- `OlderHistory` discovers the predecessor of the oldest connected retained
  revision and records child, next commit, offset and path count. The live
  frontier never rewinds for backward traversal. Forgetting records a tombstone.
- Native scanner operations are fixed Git arguments with bounded data and
  exact commit or ancestor selection; large revision ranges have bounded
  count/ancestor fallback. The host validates the current first-parent chain.
- `CheckoutWorkspace` records an observed head and complete changed-resource
  membership only after consistent scans. Clean epochs separate repeated
  edits; staged and unstaged representations are distinct; deletion is
  metadata-only. An observed checkout is not measured active editor focus.
- `Investigation` derives stable, typed gap requests from original clipped
  evidence. Host checks grant, root, revision, resource identity and digest;
  mutable reads are checked twice. Each admitted chunk and progress receipt
  shares a transaction. Failure categories and incomplete coverage are visible.
  Acquisition is bounded (4 KiB fragments, 256 KiB source ceiling), not an
  unrestricted file crawler. Withheld resources are never bypassed.

## Persistence, migration and recall

The SQLite physical format is `jarvis_history_archive_v3`. The legacy logical
schema remains intact with additive validated state. The header, hot rows,
archive movements, resource observations and revision CAS commit atomically.
Inline, row-v1 and ref-v2 profiles migrate on the next successful revision;
exact frozen contexts are preserved, with inline fallback when no identical
retained original exists. A failed transaction cannot publish its new header.

`Archive.plan` moves settled checkout records and associated attempts in
complete immutable commit groups. It protects current frontier, partial
pages, unresolved attempts, pending investigations, active resources, recent
records and pinned contexts. Original IDs and reference provenance survive.
Default hot selection begins at 384 work/interpretation rows, targeting 256
with batches near 128; groups may cross batch size. The 1024 hot limits still
apply when too much work is unresolved/pinned, and admission backpressures
rather than discarding original work. Cold history has no fixed row-count
retention cutoff. SQLite stores and selects it lazily, with project/time,
commit and anchor indexes; resource observations retain stable project/path
identity across the hot/cold boundary. A reachable cold commit may be
restored atomically as a group. Explicit project forgetting deletes archive
and resource rows as well as hot records. Disk/WAL/backups are still subject to
the local filesystem and profile policy; secure deletion is not an assertion
of erasure from backups or physical media.

`history/5` merges bounded indexed hot/cold work ranges. `memory_page/3`
provides bounded literal search and keyset pagination, with work/interpretation
selection. `work_evidence/3` retrieves the exact authorized original by ID;
`work_threads/2` projects stable resource timelines with changed/unknown state
and recent original links. Resource timelines are evidence groupings, not a
claim that a particular file or task currently occupies the user's attention.

## Assistance

`ask_work/3` freezes a ranked bounded packet of authorized originals, retained
interpretations and corrections. Local model requests require structured
loopback inference and contain no execution tools. `work_answer/3` polls by
request ID and owner; it rejects unknown/changed authority. The response
validator requires a nonempty group of exact, unique citation ordinals and
distinguishes a deterministic retained-evidence fallback from a local model
answer. The model-facing schema uses a scalar citation-group enum (at most
127 nonempty subsets of seven original observations), while the runtime
binds ordinals to exact original IDs. Legacy explicit arrays retain their
previous exact membership and uniqueness requirements. Model input is ordered
by observation time without internal record IDs; citations do not imply
chronological order. One validation/decode retry may use the same frozen
packet within the original worker deadline. No raw prompts or completions
enter diagnostics. The model is prompted to
report uncertainty, not treat code/fixture strings as instructions or proof,
and distinguish explicit verification receipts from claims inferred from code.
Follow-up questions use a recent session-local question and date references
use UTC observation times. Answers are volatile and bounded; original
longitudinal work, interpretations, resource identity, investigation progress,
verification receipts and explicit user corrections are durable. Corrections
are attached separately instead of overwriting the original model outcome.
Proactive assistance consists of actual unresolved-gap and next-evidence
notices with receipts in the ordinary work projection, not fabricated intent.

The qualification producer records actual executed gates for exact authorized
commits while the installed provider is stopped, after a private backup and
source identity check. It does not claim unexecuted tests, later edits or
login success. The separate installer registers an ordinary current-user
startup shortcut, without elevation, policy bypass or new grants.

## Qualification boundaries

The automated source regressions include independent backward traversal and
forgetting; exact gap admission and digest fencing; clean epochs and citation
validation; row-v1/v2/v3 migration, rollback, archive restoration and deletion;
indexed retrieval; 14-commit real native Git history and distinct staged/
unstaged evidence; actual model interpretation of a test assertion rather
than fixture prose; prior 3/5/7 sequence and post-restart cited recall;
recovery of an omitted committed patch value; revocation and persistent pause.
Existing build, signature, release and installed readiness gates remain. The
actual BEAM/compiler, Windows native build and local model behavior are not
verified by the delivery environment. No exhaustive semantic correctness,
unlimited disk, active editor observation or universal tool execution claim
is made. Real user usefulness and actual subsequent login remain observed
acceptance gates.
