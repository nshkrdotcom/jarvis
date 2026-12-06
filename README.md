<p align="center">
  <a href="apps/jarvis"><img src="apps/jarvis/assets/jarvis.svg" width="200" height="200" alt="Jarvis" /></a>
</p>
<p align="center">
  <a href="https://github.com/nshkrdotcom/jarvis"><img alt="GitHub" src="https://img.shields.io/badge/GitHub-jarvis-30363d?logo=github" /></a>
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-64748b" /></a>
</p>

# Jarvis

A platform-independent cognitive runtime for Elixir applications. Jarvis keeps deterministic orchestration, world state and policy at its center, with local and cloud inference as optional cognitive services.

This repository uses a poncho layout: one public Mix library and reusable source components.

- [Jarvis library](apps/jarvis/README.md) — API, quick start and architecture.
- [Architecture and host integration handoff](docs/HANDOFF.md) — implementation status, boundaries and the path to Menu Nook integration.

## Developer checks

From the repository root, run `mix format` to format the workspace. Blitz runs
the application checks in its own Mix project.

```sh
mix deps.get
(cd apps/jarvis && mix deps.get)
mix blitz.workspace format
mix blitz.workspace compile
mix blitz.workspace test
```

Weld verifies the self-contained package produced by the existing staging
script. Use a fresh staging directory outside the Git checkout so Weld sees
the package as the workspace root.

```sh
stage_dir="$(mktemp -d)/jarvis"
elixir scripts/stage_hex.exs "$stage_dir"
(
  cd tools/maintainer
  mix deps.get
  mix weld setup --root "$stage_dir"
  mix weld verify --artifact jarvis --root "$stage_dir"
)
```

## License

MIT — Copyright (c) 2026 nshkrdotcom. See [LICENSE](LICENSE).
