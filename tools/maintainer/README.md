# Package verification tools

This Mix project keeps Credo and Weld out of the Jarvis runtime. Follow the [workspace checks](../../README.md#developer-checks) to stage the package and verify it with Weld.

Use a fresh directory outside the checkout for each stage. The staging script copies the sibling core sources into the application so the package can compile on its own. Keep the Weld stage separate from any manual Hex build.

## License

MIT - Copyright (c) 2026 nshkrdotcom. See [LICENSE](../../LICENSE).
