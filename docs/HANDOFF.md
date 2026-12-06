# JARVIS — Engineering and host integration handoff

**Revision:** 0.1 · bootstrap architecture  
**Status:** Source scaffold and proposed integration contract; not a deployed or security-certified system.  
**Repository:** `https://github.com/nshkrdotcom/jarvis`  
**Target:** Elixir 1.18 / OTP 27 initially; platform-neutral library hosted by Menu Nook's existing Windows BEAM release.

## 1. Architectural decision

Jarvis is a persistent cognitive *runtime*, not an independent desktop application and not a model-driven loop. Deterministic orchestration is the first layer. Local cognition interprets admitted private context; cloud cognition operates on specifically authorized context. Neither model controls execution or grants authority.

Two repositories, one deployed BEAM for the first host:

```text
 menu-nook repository                         jarvis repository
 +---------------------------+                +--------------------------+
 | C17 / Win32 native host    |                | apps/jarvis (Mix library)|
 | tray, UI, session controls|                | core/jarvis_contracts    |
 +-------------+-------------+                | core/jarvis_core         |
               | A: native protocol           | core/jarvis_runtime      |
               v                              | core/jarvis_cognition    |
 +---------------------------+                +--------------+-----------+
 | examples/desktop          |                               |
 | bundled Elixir host       |<----- pinned Mix dependency --+
 | adapter, local UI, policy |
 +-------------+-------------+
               | B: Jarvis public API / typed host contract
               v
 +----------------------------------------------------------+
 | :jarvis library embedded in the SAME BEAM release        |
 | functional core + supervised runtime + optional cognition |
 +----------------------------------------------------------+
               | future, independently governed adapters
               +------ local inference
               +------ cloud inference through disclosure gateway
```

**A** is a process and wire boundary. **B** is an application and information-flow boundary. Neither is an OS sandbox just because the interfaces are typed. Native Nook and a BEAM running under the same unrestricted user account are separate failure domains, not independently restricted security principals. Use OS-level isolation for genuinely untrusted code or resources that need stronger enforcement. Keep Nook non-elevated and small.

No dependency direction from Jarvis into Nook, Phoenix, Windows, named pipes, tray lifecycle or application-specific adapters. Jarvis must be usable through synthetic fixtures, headless server hosts, and future Linux or mobile hosts. Host owns supervision of its adapters. Jarvis owns its canonical contracts and world state. A local host may start multiple independent runtime instances but that is not security isolation.

## 2. Delivered repository

```text
jarvis/
|-- .gitignore
|-- LICENSE
|-- README.md
|-- .github/workflows/ci.yml
|-- apps/jarvis/
|   |-- .formatter.exs
|   |-- mix.exs
|   |-- README.md
|   |-- LICENSE
|   |-- CHANGELOG.md
|   |-- assets/jarvis.svg
|   |-- lib/jarvis.ex
|   `-- test/
|-- core/
|   |-- jarvis_contracts/{README.md,lib/}
|   |-- jarvis_core/{README.md,lib/}
|   |-- jarvis_runtime/{README.md,lib/}
|   `-- jarvis_cognition/{README.md,lib/}
|-- scripts/stage_hex.exs
`-- docs/HANDOFF.md
```

One Mix application, not an umbrella or four OTP applications. The component directories are **source-only**; each has its own README, and none has its own LICENSE, CHANGELOG or `mix.exs`. `apps/jarvis/mix.exs` compiles their `lib/` directories via `../../core/...`. Keeping independent source components makes the ownership clear without path dependencies that cannot be resolved by Hex consumers. In a staged package the same Mix project compiles `core/...` under its own root.

The `:jarvis` application starts no runtime instance on dependency load. A host starts `{Jarvis, opts}` under its own supervisor. V0 uses only the Elixir/OTP standard library (including OTP `:crypto` for generation IDs). No third-party runtime dependencies, listeners, subprocess execution, native code authored by Jarvis, or UI. No runtime-generated artifacts are shipped. The only app changelog is intentionally empty except for its heading. SVG artwork is self-contained vector art, with no external image or font dependency.

### Build and verification status

The scaffold includes ExUnit tests, a Windows/Linux CI matrix, and a pure-Elixir package staging script. The delivery environment lacked Elixir and Erlang, and package retrieval was unavailable; the tests, formatter, Mix compile and Hex build **have not been executed**. File layout, references, ZIP integrity and SVG rendering are checked separately. Do not interpret the scaffold as a passing build. Run the acceptance commands below before integrating or publishing. Elixir 1.18/OTP 27 is the proposed minimum-tested target, not a verified compatibility matrix.

```sh
cd apps/jarvis
mix format
mix compile --warnings-as-errors
mix test
```

Return to the repo root, then:

```sh
elixir scripts/stage_hex.exs
cd dist/jarvis
mix compile --warnings-as-errors
mix test
```

After installing Hex, `mix hex.build` in the staged tree. Inspect package contents and compile the extracted package in a clean environment. Verify package ownership/name availability and version before publication. ExDoc metadata is configured; add a development-only ExDoc dependency when publishing documentation. Badges are intended links, not evidence of a released package. The root `.gitignore` ignores nested Mix build outputs, dependencies and local credentials, while leaving lockfiles, source and configuration trackable.

## 3. Component boundaries and dependency direction

```text
 jarvis_contracts    (data contracts; no I/O)
        ^      ^
        |      +-------------------- jarvis_cognition (future adapters)
        |
 jarvis_core         (pure reducer and deterministic policy)
        ^
        |
 jarvis_runtime      (OTP state owner; clock/entropy)
        ^
        |
 Jarvis              (public host facade)
        ^
        |
 external host       (transport, UI, permissions, OS)
```

The core never calls a host, model, wall clock, filesystem, ETS table or GenServer. It receives state plus values and returns state, results or explicit errors. The runtime supplies monotonic time and source generations, serializes admitted state transitions, and returns projections. Keep this functional-core/imperative-shell seam intact. Introduce additional GenServers only for actual independent state ownership or failure/concurrency requirements.

| Module | Status and role |
|---|---|
| `Jarvis` | Implemented public facade and child specification |
| `Jarvis.Observation` | Implemented strict, minimized canonical schema |
| `Jarvis.Command` | Implemented typed project requests; no arbitrary instructions |
| `Jarvis.Capability` | Static metadata for one verification candidate |
| `Jarvis.Proposal` | Implemented non-authorizing typed result |
| `Jarvis.Episode` | Implemented observed-focus interval and duration |
| `Jarvis.Receipt` | Reserved outcome value; no live ingestion |
| `Jarvis.Host`, `Jarvis.Host.Executor` | Future configuration/reconciliation behaviours; not dynamically invoked |
| `Jarvis.Core.Policy` | Implemented admission; effects and disclosure always denied |
| `Jarvis.Core.World` | Implemented pure reducers, projections and bounded episode history |
| `Jarvis.Runtime` | Implemented explicit instance lifecycle, serialized calls |
| `Jarvis.Cognition` | Disabled facade; no inference dispatch |
| `Jarvis.Cognition.Request`, `.Backend` | Future provider-neutral descriptors |

The larger architecture remains goals/commitments, prospective memory, semantic beliefs, durable workflows, attention, resource budgets, context compiler, local and cloud inference, and validated procedural learning. Those responsibilities should earn concrete processes and storage only through successful vertical slices. V0 has no SQLite, vector database, generic event bus, task DAG engine, generic plugin loader or shell access.

## 4. Native boundary A: Nook protocol

Retain the existing non-sensitive provider interface for compatibility. Design the new host integration as a versioned, purpose-specific protocol rather than a generic RPC API. Native integration belongs in the Nook repository and bundled Elixir host, not in this library.

```text
 C native host                           bundled Elixir host
 +-------------------+                   +---------------------+
 | user-facing safety|<-- control ------>| session controller  |
 | minimized sensors |-- observations -->| ingress adapter     |
 | user commands     |-- commands ------>| command adapter     |
 | native UI         |<-- projections ---| presentation filter |
 | trusted consent UI|<-- approvals ---->| authority adapter   |
 | native capabilities|<- requests ------| executor broker     |
 | result evidence   |-- receipts ------>| reconciliation      |
 +-------------------+                   +---------------------+
```

These are logical channels, not a mandate for seven sockets. Control must retain responsiveness under telemetry saturation. Choose the concrete transport after measuring constraints and agreeing on authentication, local endpoint ownership and session binding. Named pipes and authenticated local TLS are plausible transport candidates; loopback by itself is not authentication. For stronger isolation, use OS-enforced identities, endpoint permissions and narrowly scoped worker processes. The same user SID is not sufficient evidence that a peer is the intended process.

| Channel | Direction | Data / authority | Failure semantics |
|---|---|---|---|
| Control | Both | Mode, health, lifecycle, capability availability | Priority; safe stop; new generation after restart |
| Observations | Native -> host | Coarse activity and registered workspace/session facts | Bounded, loss-aware, resync after gap |
| Commands | Native -> host | Explicit user-originated typed requests | Request correlation; no blind retry of effects |
| Projections | Host -> native | Minimal approved view models | Latest state wins, never raw internal state |
| Authorization | Both | Operation-specific user decisions | Exact target/arguments/session/expiry; fail closed |
| Capabilities | Host -> native | Permitted native operations only | Narrow schema; recheck target and local policy |
| Receipts | Native -> host | Outcome and verification evidence | Correlate operation; unknown outcome stays unknown |

The wire envelope should identify protocol version, channel, message kind, request/correlation ID, negotiated session and boot identity. Use bounded typed data, reject invalid directions and unknown message types, validate sizes before parsing, and ensure strings never become executable code or runtime atom names. Identity comes from the authenticated transport and trusted host binding, not claims in JSON. Incompatible protocol versions fail closed. Do not add a generic native command or arbitrary process-launch endpoint to Nook.

### Existing Nook seams to preserve and tighten

Grounded in the supplied Menu Nook repository snapshot (`repomix-output(20261206-010749).xml`) and the preceding architecture review:

- `examples/desktop/mix.exs` is the host integration entry point. Keep its Windows release lifecycle and existing dashboard checks working. Mount a separate Jarvis console at `/jarvis` while retaining the legacy diagnostic UI at `/` if useful.
- `sdk/provider/lib/nook/capture_pipe.ex` (`Nook.CapturePipe`) handles the existing framed local capture stream. Its current developer/diagnostic payload is not an acceptable production Jarvis observation contract. Do not route it directly into this library. Minimize at the native source and again at host admission; do not reconstruct typed text. The normal Jarvis profile should not collect sensitive content, raw keys, full window titles or clipboard bodies.
- `protocol/provider-v1.md` defines a loopback developer profile for non-sensitive actions. Preserve boot identity, request correlation and no blind replay. Add a separately reviewed sensitive-operation profile before extending it with any high-impact capability.
- `protocol/clipboard.md` distinguishes metadata and optional preview. Keep preview out of ambient Jarvis. Clipboard changes do not grant content access.
- `src/control.c` provides an independent native control surface. Preserve native pause/stop, connection state and consent controls even when the BEAM is unavailable. Do not mistake a BEAM acknowledgement for native capture shutdown.

No changes have been made to Menu Nook in this delivery. Its production minimization, IPC authentication and host-side safety controls remain integration blockers.

## 5. Application boundary B: Jarvis host contract

The outer Elixir application translates native protocol messages into canonical values. It is trusted application code, but must still treat transport data, model output and user content as untrusted data. It must not simply forward all messages to the inner runtime. Jarvis exposes narrow calls rather than a universal dispatch bus. Use adapter-specific ingress, presentation and execution interfaces.

### Implemented API and state lifecycle

| Call | Request / result | Host obligation |
|---|---|---|
| `Jarvis.start_link(opts)` | `{:ok, pid}` or start error | Trusted bounded config; supervise instance |
| `Jarvis.connect_source(server, id)` | `{:ok, generation}` or rejection | Verify source peer; bind returned generation to current transport connection |
| `Jarvis.ingest(server, observation)` | `:ok` / `{:error, reason}` | Minimize, validate, serialize per source, enforce producer limits |
| `Jarvis.disconnect_source(server, id, generation)` | `:ok` / rejection | Detect disconnect or heartbeat loss; use matching generation |
| `Jarvis.snapshot(server)` | Bounded map of current sources and episodes | Filter to audience; never expose raw state or publish to unrestricted topic |
| `Jarvis.command(server, command)` | Status map or `%Jarvis.Proposal{}` | Authenticate command origin; explicit intent is not effect approval |
| `Jarvis.pause(server)` | `:ok` | Stop native intake separately; stop/deny actual host operations |
| `Jarvis.resume(server)` | `:ok` | Reestablish fresh native and Jarvis sessions |

```text
 UNREGISTERED --> rejected
 registered, disconnected
          |
       connect (fresh generation)
          v
 connected, session unknown
          | session active + fresh workspace
          v
 active projection / optional focus interval
          | lock, idle, gap, disconnect, pause
          v
 clear focus; close interval; invalidate as appropriate
          |
 fresh session state, or reconnect if generation invalidated
```

Each source has a runtime-issued generation, positive monotonic sequence, admitted session status, optional registered project and coarse engagement. An old generation or duplicate/out-of-order sequence cannot update state. A gap advances the stream position, invalidates current focus, and closes the interval at the last admitted observation; the host then sends a fresh active-session and workspace snapshot. Host-generated sequence numbers must preserve known transport gaps: do not silently renumber a lossy native stream into an apparently complete sequence. If translating heterogeneous native sequences, explicitly invalidate and reconnect on detected loss instead. Source generations are opaque correlation tokens, not authentication credentials.

Only registered project IDs (or `nil`) cross the workspace seam. Register opaque IDs and resolve native app/project identity inside the host. Avoid encoding actual paths, titles or sensitive content into IDs. Use the session state from authenticated host observation, not a model guess. Source freshness is host-owned: detect disconnection, stalled producers or lock transitions and invalidate. V0 has no automatic heartbeat timer. Monotonic time is runtime-local; focus durations reflect observed intervals, not proof of continuous work. For disconnect/reconnect/pause the end time is when the runtime receives the invalidation, not necessarily when the original native transition occurred. Do not compare monotonic timestamps across runtime boots.

### Host-side admission and overload

Use a bounded admission queue or pull/credit approach. Conflate replaceable state, discard unnecessary high-frequency data, track losses, and protect a control path from data-plane congestion. Enforce frame and payload limits before decoding. `GenServer.call` serializes requests but does not guarantee bounded mailboxes or cancellation on timeout. The library bounds accepted state (32 sources, 256 projects, up to 256 episodes; defaults in code), not the amount of arbitrary data a malicious in-VM caller can allocate. Do not log rejected payloads; review host and VM crash diagnostics, error reporting, memory dumps and system swap separately. `pause` invalidates source generations and proposals are denied while paused; existing history remains. A true privacy clear/delete operation and persistence retention policy are future work.

### Read and write semantics

`snapshot` is a host projection, not a public endpoint. The host chooses which fields can appear in the tray or LiveView. Native status requests should use a narrow projection, not a copy of the world's entire state. Keep private observations, domain facts, operation receipts, UI events and future disclosure candidates on distinct interfaces. `project_status` is a read-only command; `propose_verification` is an inert description of a candidate operation. V0 does not issue authenticated grants, execute operations, accept receipts or expose an effect dispatch callback. It is deliberately impossible to make a shell command run through this library as delivered.

## 6. Internal trust and information flow

```text
 Z0 HOST INGRESS
     | validated minimal observation         | authenticated host command
     v                                       v
 Z1 PRIVATE DATA ----------------------> Z2 CONTROL KERNEL
     | task-specific context                 | approved projection
     v                                       v
 Z3 LOCAL COGNITION                     Z6 PRESENTATION ---> host UI
     | validated findings / proposals        ^
     +-----------------------> Z2 -----------+
                                 |
                                 | future typed authorized operation
                                 v
                              Z4 EXECUTION ---> host / restricted worker
                                 ^                 |
                                 +---- receipt ----+

 Z1 private evidence ---> Z5 DISCLOSURE GATE ---> approved cloud request
                                               cloud result -> Z0/Z2 as data
```

These zones are logical responsibilities, not distinct OS processes inside the shared VM. A model can receive private context without gaining operational authority. A host can expose a projection without gaining unrestricted access to every private observation. A local model output inherits its source confidentiality; it cannot label its own output releasable. Confidentiality and authority are independent dimensions.

**Invariant:** Every side effect requires independent validation by each responsible enforcement layer. A Jarvis proposal is not a grant. The host may deny what Jarvis would otherwise permit. The native broker may deny what the host would otherwise permit. None can grant itself more authority through an untrusted data field. If a decision is missing, stale, or unknown, deny.

Future operation lifecycle (not implemented):

```mermaid
stateDiagram-v2
    [*] --> Proposed
    Proposed --> Denied: invalid or policy denied
    Proposed --> AwaitingConsent: validated candidate
    AwaitingConsent --> Denied: rejected or expired
    AwaitingConsent --> Authorized: exact scoped approval
    Authorized --> Denied: preconditions changed
    Authorized --> Running: revalidate at executor
    Running --> Verified: evidence accepted
    Running --> Failed
    Running --> Cancelled
    Running --> Uncertain: outcome unconfirmed
    Uncertain --> Reconciled: inspect actual state
```

Operation IDs, exact normalized arguments, target identity, session, policy revision, expiration and required approval must all be bound before dispatch. Revalidate immediately before use. Never treat model-generated approval claims as user consent. Separate approval from execution and verify results against actual external evidence. Use idempotency where supported; when effect outcome is unknown, reconcile rather than automatically replay. Design cancellation as best effort, not guaranteed reversal. Independent native controls must stop admitting new work and deny new native effects even when Jarvis is unavailable. A process tree manager can contain lifecycle and resource use, but does not by itself restrict file or network authority.

### Threat model and non-goals

| Threat | Intended defense | Current state |
|---|---|---|
| Unexpected input / malformed values | Strict schema, bounded configured state | Implemented for admitted Elixir values; wire parsing is host work |
| Replayed/stale source events | Per-generation sequence checks | Implemented; not authentication |
| Private data in logs / storage | Source minimization, retention and diagnostics policy | Minimal schema and volatile state; host review pending |
| Prompt injection | Treat all model/content output as data; typed proposals | No model invocation or effect dispatch in V0 |
| Cloud disclosure | Purpose-bound authorized context; controlled egress | Denied in V0 |
| Compromised worker or VM | OS isolation and independent enforcement | Not implemented; do not claim containment |
| Overload | Bounded upstream queues, coalescing, resource budgets | State bounds only; host backpressure required |
| Crash, restart, ambiguous effect | Explicit boot/session identity, durable journal and reconciliation | Source reconnect supported; durable jobs deferred |

## 7. Local and cloud inference — integration sequence

Do not add `inference`, `ollixir_sdk` or `llama_cpp_sdk` until the pure L0 loop is validated. Then integrate pinned, verified releases from Hex; use their documented APIs, not guessed version constraints. The supplied conversation states that all three were recently published, but no SDK source or current package API was verified for this scaffold.

```text
 cognitive task
      |
      v
 context compiler + classification + policy
      |
      +--> L0: deterministic result / no inference
      |
      +--> L1: private context, eligible local backend only
      |
      +--> L2: approved projection, disclosure gateway,
               configured destination and budget
      |
 structured result validation -> fact/proposal interface -> kernel
```

The future backend contract should take a bounded typed task, immutable authorized context, required locality, deadline, quality/compute budget, and expected output schema. Select a backend only from an operator-configured registry. Validate results, attach provenance and avoid importing model assertions directly as confirmed facts. Local-only work must not silently fall back to a remote provider. Endpoint address alone is not proof of compute locality or non-retention; review the backend implementation, deployment and logging. Keep credentials and raw/irrelevant context outside the model interface. Any remote dispatch path needs a separate release gate, purpose-specific projections, destination policy, explicit user authorization where applicable, and a verifiable receipt/audit policy. In a shared VM, this is a code-path guarantee unless externally enforced; stronger guarantees require OS-level egress restrictions.

Prioritize interactive work over active workflow reasoning, then situation-change interpretation, episode consolidation and idle maintenance. Bounded queues, cancellation, coalescing and local CPU/GPU pressure should never block observation admission. Local inference unavailable -> L0 continues. Cloud unavailable -> no remote task. No idle model calls without meaningful work.

## 8. Implementation plan and gates

| Milestone | Scope | Acceptance gate |
|---|---|---|
| 0 — repository | This scaffold; source components, contracts, tests, docs | Compile and pass ExUnit on Linux/Windows; staged source compiles |
| 1 — fake host | Deterministic synthetic input, explicit commands, host conformance fixtures | Replay identical results; validate rejection, disconnect and pause |
| 2 — Nook host | Minimized native sensor profile; host adapter; `/jarvis` UI | No raw keyboard, title or clipboard body in Jarvis; disconnect/gap recovery; legacy dashboard unaffected |
| 3 — secure native profile | Authenticated sessions, channel validation, bounded ingress, native kill/pause | Unauthorized messages rejected; control works under load; local diagnostics reviewed |
| 4 — verified capabilities | Registered low-risk workflows, separate consent and execution broker, restricted workers where required | Negative authorization and stale-target tests; reconcile unknown outcomes; no arbitrary model shell |
| 5 — persistence | Local episode/goal/receipt schema, retention and correction/deletion | Recovery tests; no raw sensor persistence; bounded data |
| 6 — L1 | Pinned local inference adapters and private semantic consolidation | Local-only routing and failure tests; no capture stall or remote fallback |
| 7 — L2 | Context compiler and release gateway | Disclosure denial and provenance tests; destination/budget checks |
| 8 — learning | Validated procedural workflows, preferences and prospective memory | Reusable versioned skills never expand permissions |

The first real host vertical slice should be **registered project focus -> world projection -> explicit status command -> non-authorizing verification proposal**. Next add one carefully reviewed verification workflow with an actual receipt. Do not move into model integration merely because a model is available. First establish that the deterministic layer gives useful results and that the bridge behaves correctly under restart, disconnect and overload.

### Recommended integration tests beyond the included unit tests

- Native pause invalidates producer state even if BEAM is dead; lock and private contexts fail closed; no sensitive diagnostic stream enters Jarvis.
- Native/host contract fixtures verify version and direction, invalid/oversize input, stale sessions and limits; no unsafe atom creation from external strings.
- Transport loss triggers a visible stale projection and a complete resync; reconnection cannot revive previous authority.
- Every host view is projected to its intended audience; rejected data cannot appear in logs or UI.
- With actual execution added, test consent expiry, argument mismatch, target change, duplicated request, cancellation, crash during effect and restart reconciliation.
- With inference added, use fake backends to test disabled, local-only, unavailable, and denied egress modes; test indirect prompt injection with harmless synthetic content.

## 9. Handoff to the Nook repository

Recommended starting dependency during local development:

```elixir
# examples/desktop/mix.exs -- adjust path for checkout arrangement
{:jarvis, path: System.fetch_env!("JARVIS_APP_PATH")}
```

Or, after the repo exists, a pinned Git dependency with `subdir: "apps/jarvis"` (full checkout, not `sparse`, because sibling components are required). Mix 1.18 documents `subdir` and path dependencies: <https://mix.hexdocs.pm/1.18.0/Mix.Tasks.Deps.html>. After publication, switch to a verified version requirement and lockfile.

Host supervision should start `{Jarvis, name: NookDesktop.Jarvis, sources: ["desktop"], projects: configured_ids}` before the host adapter begins admitting observations. Adapter restart or native connection replacement must obtain a fresh Jarvis generation. If the Jarvis worker restarts, its state is intentionally volatile: host must detect replacement, reconnect and resubmit only current normalized state, not replay unbounded historical capture. Keep the native transport endpoint and diagnostic dashboard separate from Jarvis's library API. Use a fake host and fake Jarvis at the respective seams so the two repositories can evolve independently.

**Release blocker:** Compile and test this starter on your actual toolchain. Then implement the minimized and authenticated native bridge in Menu Nook. Do not interpret the reserved behaviours, inert proposal values or disabled cognition interface as production authorization, persistence or inference functionality.

The central design remains: **Nook embodies Jarvis; the bundled Elixir application mediates its host; Jarvis owns its deterministic cognitive state; models provide replaceable reasoning.**
