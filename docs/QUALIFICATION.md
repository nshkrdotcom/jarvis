# Current qualification

See [WORLD_MODEL_STATUS.md](WORLD_MODEL_STATUS.md) for the living source
baseline, milestone coverage, evidence and next actions. The current iteration
is a source candidate; Elixir/OTP, Mix, SQLite execution, actual local model
completion and native integration have not been exercised in this environment.
The dependency locks and supported toolchain declaration remain unchanged.

The next qualification is on the user's Ubuntu server, using the existing
Blitz/Mix workspace and a fresh external stage when appropriate. Run the focused
world-loop scenarios and existing suite; fix formatting, compilation or
runtime failures rather than weakening the tests. Real Ollixir integration is
separate from the mock adapter scenarios. Do not report mock activity as native
capture or a simulated scan as real Git evidence.
