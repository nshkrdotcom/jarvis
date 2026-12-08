# Qualification

[WORLD_MODEL_STATUS.md](WORLD_MODEL_STATUS.md) is the authority for observed
results and full-scope progress. WM-02 passed portable source and real
Git/SQLite smoke; WM-03 stopped at a redundant compiler clause. WM-04 removes
that clause and extends source with reviewed resource acquisition and durable
model questions. No current BEAM runtime in delivery environment. Format,
compile, ExUnit, actual model and package verification remain pending.

## Lean next host gate

Run on the user-controlled checkout, not in a release or production profile:

```bash
cd ~/p/g/n/jarvis
mix setup --locked
mix format
git diff --check
mix quality --release
git diff --stat
```

Record actual results. No dependency lock changes expected; review formatter
changes before committing. Current expected normal test declarations: 46;
real_checkout opt-in: 1. The new integrated scenario exercises actual SQLite
and a disposable file through a trusted fixture executor; inference is mock.
Run existing real Git/SQLite smoke only when the source gate is green:

```bash
ROOT="$HOME/p/g/n/jarvis"
mkdir -p /tmp/jarvis
RUN="$(mktemp -d /tmp/jarvis/wm04-git.XXXXXXXX)"
chmod 700 "$RUN"
cd "$ROOT/apps/jarvis"
JARVIS_SMOKE_GIT="$(command -v git)" \
JARVIS_SMOKE_CHECKOUT="$ROOT" \
JARVIS_SMOKE_PRIVATE_PARENT="$RUN" \
  mix test --warnings-as-errors --include real_checkout test/git_scan_test.exs
```

## Reuse the real local consumer

Prior actual attempt used installed `esc-qwen3:14b-nothink` and loopback
Ollama. It reached automatic cognition, failed with `invalid_interpretation`,
and did not reach scan or restart. Exact returned JSON not captured. WM-04
uses per-request refs and error categories; improvement needs live verification.
Reuse the existing synthetic consumer rather than creating another harness:

```bash
(
  set -euo pipefail
  umask 077
  export ROOT="$HOME/p/g/n/jarvis"
  PREV=/tmp/jarvis/wm02-real.C02X7FOr
  mkdir -p /tmp/jarvis
  export RUN="$(mktemp -d /tmp/jarvis/wm04-local.XXXXXXXX)"
  export FIXTURE="$RUN/fixture"
  export JARVIS_LOCAL_MODEL=esc-qwen3:14b-nothink
  curl --noproxy '*' -fsS --max-time 5 http://127.0.0.1:11434/api/tags >/dev/null
  mkdir -p "$FIXTURE" "$RUN/consumer"
  git init -q -b main "$FIXTURE"
  printf 'Synthetic Jarvis qualification fixture\n' > "$FIXTURE/fixture.txt"
  cp "$PREV/consumer/"{mix.exs,mix.lock,smoke.exs} "$RUN/consumer/"
  cd "$RUN/consumer"
  mix deps.get --check-locked
  mix run smoke.exs 2>&1 | tee "$RUN/live.log"
  ollama ps
)
```

If the real consumer fails, preserve the new sanitized reason and inspect the
synthetic model response only. Use actual `WorldModel.Interpretation.prompt/1`,
`model_input/1`, `schema/1` and `reconcile/2` to reproduce the same request
with Inference, and compare to native loopback API if needed. Don't weaken
validation or claim success based on health. A working local model can later
qualify the resource interpretation route with an explicitly approved fixture.

## Package and dependency checks

Use separate fresh external stages for independent Hex build and Weld. The
stage starts from app lock; ExDoc resolves within stage. Do not publish.
WM-03 added `mix.lock` to preserved inventory, but verify not reached yet.
See root README for Weld procedure. Maintainer Weld 0.20.3 locks hex_core
0.21.1 (two HIGH advisories); resolver update stayed at same version, 0.22.0
outside declared constraint. Treat security remediation as separate reviewed
maintainer work, not an app lock change; avoid authentication/publish flows.
Current build cannot certify fixed versions or API compatibility.
