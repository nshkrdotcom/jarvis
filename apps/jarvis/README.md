<p align="center">
  <a href="https://github.com/nshkrdotcom/jarvis"><img src="assets/jarvis.svg" width="200" height="200" alt="Jarvis" /></a>
</p>
<p align="center">
  <a href="https://hex.pm/packages/jarvis"><img alt="Hex" src="https://img.shields.io/hexpm/v/jarvis?color=64748b" /></a>
  <a href="https://hexdocs.pm/jarvis"><img alt="HexDocs" src="https://img.shields.io/badge/HexDocs-jarvis-64748b" /></a>
  <a href="https://github.com/nshkrdotcom/jarvis"><img alt="GitHub" src="https://img.shields.io/badge/GitHub-jarvis-30363d?logo=github" /></a>
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-64748b" /></a>
</p>

# Jarvis

**A host-embedded, platform-independent cognitive runtime for Elixir.**

Jarvis is a deterministic operating layer for intelligent applications. The kernel maintains authoritative state, policy and workflow intent; optional local and remote inference services supply semantic interpretation and reasoning. Models do not grant themselves permissions or own the runtime.

This initial `0.1.0` source scaffold implements the L0 vertical slice. It does not publish, install or start a desktop assistant, collect raw input, execute commands or invoke inference. Hex and HexDocs links are intended package destinations, not a claim that this repository or version has been published or that the package name is available.

## Architecture

```text
Host application (e.g. NookDesktop; separate repository)
  |  Owns OS adapters, authentication, UI, native operations
  |  Jarvis public API / typed value contracts
  v
+--------------------------------------------------------+
| :jarvis  (one Mix library, one embedded runtime)        |
|                                                        |
|  Runtime shell -------> Functional core                |
|  GenServer / clock      admission / reducers / policy  |
|        |                     |                         |
|        +--- projection <-----+                         |
|                                                        |
|  Cognition contracts (disabled in V0)                   |
|  L1 local inference / L2 disclosure-gated reasoning      |
+--------------------------------------------------------+
```

The repository uses a poncho-style source layout. `apps/jarvis/mix.exs` is the **only** Mix project. Root-level `core/jarvis_*` directories are source components compiled into that application, not path dependencies or separately started OTP applications. There is no umbrella, NIF, Phoenix dependency, Windows dependency, external dependency, listener or inference daemon.

| Component | Responsibility |
| --- | --- |
| `jarvis_contracts` | Canonical observations, commands, proposals, capabilities and host contracts |
| `jarvis_core` | Pure policy and deterministic world/episode reducers |
| `jarvis_runtime` | Host-supervised instance, monotonic clock, generation lifecycle |
| `jarvis_cognition` | Disabled inference facade and provider-neutral future contracts |

## Requirements and local development

Elixir 1.18+ and OTP 27+ are the initial target (the existing Nook toolchain). Runtime tests are designed for Linux and Windows. No Hex installation is needed to compile or test the checkout.

From the repository root:

```sh
cd apps/jarvis
mix compile
mix test
iex -S mix
```

From another local Mix project, reference the application directory (adjust the path for your checkout):

```elixir
defp deps do
  [{:jarvis, path: "../jarvis/apps/jarvis"}]
end
```

When consuming via a Git dependency, use the repo's `apps/jarvis` subdirectory (`sparse: "apps/jarvis"` is **not** suitable because sibling core sources are required; use a full checkout with `subdir: "apps/jarvis"`). Verify the Git dependency against your Mix version. For deployment, prefer the self-contained staged package or a pinned published package once available.

## Quick start

Start explicitly from a trusted host supervision tree:

```elixir
children = [
  {Jarvis, name: MyHost.Jarvis,
   sources: ["desktop"], projects: ["menu-nook"], episode_limit: 64}
]

{:ok, _supervisor} = Supervisor.start_link(children, strategy: :one_for_one)
```

In IEx, alternatively start a single instance directly. The following uses synthetic, minimized observations (no native capture):

```elixir
alias Jarvis.{Command, Observation}

{:ok, jarvis} = Jarvis.start_link(sources: ["desktop"], projects: ["menu-nook"])
{:ok, generation} = Jarvis.connect_source(jarvis, "desktop")

:ok = Jarvis.ingest(jarvis, %Observation{
  source_id: "desktop", generation: generation, sequence: 1,
  kind: :session, data: %{state: :active}
})

:ok = Jarvis.ingest(jarvis, %Observation{
  source_id: "desktop", generation: generation, sequence: 2,
  kind: :workspace, data: %{project_id: "menu-nook"}
})

Jarvis.snapshot(jarvis)

{:ok, %{project_id: "menu-nook", focused_sources: ["desktop"]}} =
  Jarvis.command(jarvis, %Command{
    request_id: "status-1", kind: :project_status, project_id: "menu-nook"
  })

{:ok, proposal} = Jarvis.command(jarvis, %Command{
  request_id: "verify-1", kind: :propose_verification, project_id: "menu-nook"
})

# A proposal is not approval; no process is launched.
{:error, :effects_disabled} = Jarvis.Core.Policy.effect(proposal)

:ok = Jarvis.pause(jarvis)
:ok = Jarvis.resume(jarvis)
# Resume requires a fresh connect_source/2 and a session snapshot.
```

## Host API

| Function | Semantics |
| --- | --- |
| `start_link/1`, `child_spec/1` | Explicitly start one host-managed instance |
| `connect_source/2` | Open an enrolled source; rotate its generation |
| `disconnect_source/3` | Invalidate the matching generation and close focus |
| `ingest/2` | Validate one minimized observation and update world state |
| `snapshot/1` | Read a bounded host projection |
| `command/2` | Read-only project status or a non-authorizing proposal |
| `pause/1`, `resume/1` | Suspend observation/proposal admission and require reconnect |

An observation must have a registered source ID, runtime-issued generation, positive increasing sequence number and one of three exact data schemas:

| Kind | Data |
| --- | --- |
| `:session` | `%{state: :active \| :idle \| :locked \| :unknown}` |
| `:workspace` | `%{project_id: registered_id_or_nil}` |
| `:activity` | `%{engaged: boolean}` |

Extra fields, unknown projects, stale generations and duplicate sequences are rejected. Sequence gaps invalidate focus and require a fresh active-session observation and workspace update. IDs must be short, opaque, configured identifiers, not filenames, titles or typed text. Focus episodes are observational intervals, not verified activity or inferred user intent. Pause invalidates all source generations but does not erase existing episodes. Disconnect and heartbeat detection remain the host's responsibility.

### Security and trust

Jarvis accepts calls from **trusted host code** only. This API is not a network protocol, an authentication service, or a security sandbox. Modules in the same BEAM VM share the same underlying process authority. The host must bound transport frames, authenticate peers, rate-limit ingress, restrict projections, handle stale sessions, and keep privileged operations in appropriate OS-enforced isolation. The library does not persist, export or reconstruct passive user input. Do not forward raw diagnostic events or enable passive sensitive-content capture.

The starter bounds configured sources (32), projects (256), retained episodes (0–256; default 64) and individual ID and sequence representations. It does not provide a hard BEAM mailbox limit or protection from malicious in-VM code. A GenServer call timeout does not prove the call was cancelled. Durable storage, approvals, effect dispatch, local inference and cloud disclosure are intentionally unimplemented and fail closed or have no callable path.

## Packaging and Hex

Sibling source directories are not inside the application root in a checkout. The stage script assembles a self-contained tree, preserving one canonical copy of each component in the Git repository:

```sh
# From repository root; creates a new dist/jarvis directory.
elixir scripts/stage_hex.exs
cd dist/jarvis
mix test
# Install Hex separately, then inspect the package before publishing:
mix hex.build
```

Checkout `mix hex.build` and `mix hex.publish` have a convenience guard directing developers to stage first. Do not publish directly from the checkout. Verify the package name, version, included files, compile/test the extracted package, and add an ExDoc dev dependency before generating/publishing HexDocs. Documentation metadata is preconfigured; ExDoc itself is intentionally not a dependency of this zero-dependency scaffold. The staging script refuses to overwrite an existing destination. Release and tag only after the required tests pass.

## Roadmap

- L0: bounded observations and state, host contract conformance, typed proposal lifecycle, then verified execution and local persistence.
- L1: optional `inference`, `ollixir_sdk`, `llama_cpp_sdk` integration with explicit private-only routing and bounded scheduling.
- L2: purpose-bound context compilation, independently enforced disclosure, and approved remote reasoning.
- Later: durable goals, memory retrieval, validated reusable skills, voice and other host integrations.

The [architecture handoff](https://github.com/nshkrdotcom/jarvis/blob/main/docs/HANDOFF.md) describes the boundary protocol and implementation sequence. In a checkout, see `../../docs/HANDOFF.md`.

## License

MIT — Copyright (c) 2026 nshkrdotcom. See [LICENSE](LICENSE).
