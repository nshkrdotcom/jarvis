# Live consumer fixture

This Mix project exercises Jarvis from a separate application. It loads the [Git scanner example](../../apps/jarvis/examples/git_scan.exs) and supplies a synthetic project, a reviewed text resource and a local model. Use a disposable checkout and profile for this test.

`smoke.exs` reads `ROOT` for the Jarvis checkout, `FIXTURE` for the synthetic repository and `JARVIS_LOCAL_MODEL` for the model name. Set `WORLD_PROFILE` to choose the profile directory or supply `RUN` to use its `world-profile` subdirectory.

The fixture has its own lockfile. See [qualification](../../docs/QUALIFICATION.md) for dependency checks and the separate live service trials.

## License

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](../../LICENSE).
