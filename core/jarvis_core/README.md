# jarvis_core

The pure functional core: admission policy, deterministic world-state transitions, bounded episodes and command decisions. All time and generations enter as explicit values. State is ordinary immutable Elixir data. No GenServer, file, network, model or OS calls.

Depends only on `jarvis_contracts`. Compiled into the single `:jarvis` application.
