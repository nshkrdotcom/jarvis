#!/usr/bin/env bash
# Portable source, real persistence, synthetic local cognition and package QC.
# Does not commit, push, publish, or read private user resources.
set -Eeuo pipefail
umask 077

export ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p /tmp/jarvis
export RUN="${1:-$(mktemp -d /tmp/jarvis/portable.XXXXXXXX)}"
mkdir -p "$RUN"
RUN="$(cd "$RUN" && pwd)"
export RUN
export JARVIS_LOCAL_MODEL="${JARVIS_LOCAL_MODEL:-esc-qwen3:14b-nothink}"
CONSUMER="$ROOT/scripts/live_consumer"
export FIXTURE="$RUN/fixture"

trap 'echo "STOP: ${gate_name:-setup}; evidence: $RUN" >&2' ERR
cd "$ROOT"
echo "Evidence: $RUN"
gate() {
  gate_name="$1"
  shift
  printf '\n========== %s ==========\n' "$gate_name"
  "$@" 2>&1 | tee "$RUN/$gate_name.log"
  echo "$gate_name: PASS" | tee -a "$RUN/summary.txt"
}


format_source() {
  mix format
  (
    cd apps/jarvis
    find lib test examples ../../core -type f \( -name '*.ex' -o -name '*.exs' \) -print0 |
      xargs -0 mix format
    mix format --check-formatted
  )
  mix format scripts/*.exs scripts/live_consumer/*.exs
  mix format --check-formatted
}

if [[ "${2:-}" == "--resume-visual" ]]; then
  for name in setup format source workload real-git local-loop history-summary wall-clock weld hex; do
    grep -qx "$name: PASS" "$RUN/summary.txt"
  done
  sha256sum -c "$RUN/locks.sha256"
else
if [[ "${2:-}" == "--resume-wall-clock" ]]; then
  # Fixture-only repair: keep the completed live and accelerated regressions.
  for name in setup format source workload real-git consumer-lock local-loop history-summary; do
    grep -qx "$name: PASS" "$RUN/summary.txt"
  done
  sha256sum -c "$RUN/locks.sha256"
  sha256sum -c "$RUN/consumer-lock.sha256"
  cmp "$CONSUMER/mix.lock" "$RUN/consumer/mix.lock"
  gate format-repair format_source
  gate source-repair mix quality --release
  if [[ -f "$RUN/wall-clock.log" ]]; then
    RETRY="$(mktemp -d "$RUN/wall-clock-retry.XXXXXXXX")"
    cp "$RUN/wall-clock.log" "$RETRY/previous.log"
    if [[ -d "$RUN/wall-clock" ]]; then
      mv "$RUN/wall-clock" "$RETRY/profile"
    fi
  fi
else
if [[ "${2:-}" == "--resume-local" ]]; then
  # Source-only citation repair: retain completed persistence/workload gates.
  for name in setup format source workload real-git consumer-lock; do
    grep -qx "$name: PASS" "$RUN/summary.txt"
  done
  sha256sum -c "$RUN/locks.sha256"
  sha256sum -c "$RUN/consumer-lock.sha256"
  cmp "$CONSUMER/mix.lock" "$RUN/consumer/mix.lock"
  RETRY="$(mktemp -d "$RUN/local-retry.XXXXXXXX")"
  cp "$RUN/local-loop.log" "$RETRY/previous.log"
  export WORLD_PROFILE="$RETRY/world-profile"
  export HISTORY_PROFILE="$RETRY/history-profile"
  gate format-repair format_source
  gate source-repair mix quality --release
  cp "$CONSUMER/smoke.exs" "$RUN/consumer/smoke.exs"
  gate local-loop bash -euo pipefail -c '
    cd "$RUN/consumer"
    mix deps.get --check-locked
    timeout 8m mix run smoke.exs
  '
  grep -Fq REAL_LOCAL_WORLD_LOOP_VERIFIED "$RUN/local-loop.log"
  grep -Fq TASK_RESUMPTION_VERIFIED "$RUN/local-loop.log"
  grep -Fq TASK_QUESTION_ASSISTANCE_VERIFIED "$RUN/local-loop.log"
  grep -Fq TASK_STEP_REVIEW_VERIFIED "$RUN/local-loop.log"
  grep -Fq HOST_FRAME_VERIFIED "$RUN/local-loop.log"
  grep -Fq HOST_PRESENTATION_VERIFIED "$RUN/local-loop.log"
elif [[ "${2:-}" == "--resume-history" ]]; then
  # Requalify changed source; retain earlier measured fixture gates.
  for name in setup format source workload real-git local-loop; do
    grep -qx "$name: PASS" "$RUN/summary.txt"
  done
  sha256sum -c "$RUN/locks.sha256"
  RETRY="$(mktemp -d "$RUN/history-retry.XXXXXXXX")"
  cp "$RUN/history-summary.log" "$RETRY/previous.log"
  export HISTORY_PROFILE="$RETRY/profile"
  gate format-repair format_source
  gate source-repair mix quality --release
else
  export HISTORY_PROFILE="$RUN/history-profile"
test ! -e "$RUN/summary.txt"
mkdir -p "$RUN"/{private,fixture,consumer}
sha256sum mix.lock apps/jarvis/mix.lock tools/maintainer/mix.lock > "$RUN/locks.sha256"

# Verify the selected model is installed on the expected loopback endpoint.
curl --noproxy '*' -fsS --max-time 5 \
  http://127.0.0.1:11434/api/tags > "$RUN/models.json"
uv run --no-project --isolated --offline --python 3.12.15 - <<'PY'
import json
import os
from pathlib import Path
name = os.environ['JARVIS_LOCAL_MODEL']
models = json.loads((Path(os.environ['RUN']) / 'models.json').read_text())['models']
model = next((m for m in models if m.get('name') == name), None)
assert model is not None, name
assert not model.get('remote_host') and 'cloud' not in name.lower()
print('Selected local model:', name)
PY


gate setup mix setup --locked
gate format format_source
git diff --check
gate source mix quality --release

gate workload bash -euo pipefail -c '
  cd "$ROOT/apps/jarvis"
  timeout 10m mix run ../../scripts/sustained_workload.exs "$RUN/workload"
'
grep -Fq SUSTAINED_WORKLOAD_VERIFIED "$RUN/workload.log"
grep -Fq TASK_STEP_WORKLOAD_VERIFIED "$RUN/workload.log"

gate real-git bash -euo pipefail -c '
  cd "$ROOT/apps/jarvis"
  JARVIS_SMOKE_GIT="$(command -v git)" \
  JARVIS_SMOKE_CHECKOUT="$ROOT" \
  JARVIS_SMOKE_PRIVATE_PARENT="$RUN/private" \
    mix test --warnings-as-errors --include real_checkout test/git_scan_test.exs
'

git init -q -b main "$FIXTURE"
printf '%s\n' 'Synthetic release note: qualification remains pending.' > "$FIXTURE/fixture.txt"
prepare_consumer() {
  cp "$CONSUMER/"{mix.exs,smoke.exs} "$RUN/consumer/"
  if [[ -f "$CONSUMER/mix.lock" ]]; then
    cp "$CONSUMER/mix.lock" "$RUN/consumer/mix.lock"
  else
    # One-time bootstrap: extend the app's exact locked dependency set with
    # the documented optional host dependency, then retain the new lock.
    cp "$ROOT/apps/jarvis/mix.lock" "$RUN/consumer/mix.lock"
    (cd "$RUN/consumer"; mix deps.get)
  fi

  elixir -e '
    [app, consumer] = System.argv()
    {app, _} = Code.eval_file(app)
    {consumer, _} = Code.eval_file(consumer)
    unless Map.take(consumer, Map.keys(app)) == app, do: raise("App lock entries changed")
    unless match?({:hex, :ollixir, "0.2.1", _, _, _, _, _}, consumer[:ollixir]),
      do: raise("Unexpected Ollixir lock")
  ' "$ROOT/apps/jarvis/mix.lock" "$RUN/consumer/mix.lock"

  (cd "$RUN/consumer"; mix deps.get --check-locked)
  if [[ ! -f "$CONSUMER/mix.lock" ]]; then
    cp "$RUN/consumer/mix.lock" "$CONSUMER/mix.lock"
  fi
  sha256sum "$CONSUMER/mix.lock" > "$RUN/consumer-lock.sha256"
}
gate consumer-lock prepare_consumer

gate local-loop bash -euo pipefail -c '
  cd "$RUN/consumer"
  timeout 8m mix run smoke.exs
'
grep -Fq REAL_LOCAL_WORLD_LOOP_VERIFIED "$RUN/local-loop.log"
grep -Fq TASK_RESUMPTION_VERIFIED "$RUN/local-loop.log"
grep -Fq TASK_QUESTION_ASSISTANCE_VERIFIED "$RUN/local-loop.log"
grep -Fq TASK_STEP_REVIEW_VERIFIED "$RUN/local-loop.log"
grep -Fq HOST_FRAME_VERIFIED "$RUN/local-loop.log"
grep -Fq HOST_PRESENTATION_VERIFIED "$RUN/local-loop.log"

fi

gate history-summary bash -euo pipefail -c '
  cd "$RUN/consumer"
  timeout 3m mix run "$ROOT/scripts/history_summary_smoke.exs" "$HISTORY_PROFILE"
'
grep -Fq REAL_LOCAL_HISTORY_SUMMARY_VERIFIED "$RUN/history-summary.log"
grep -Fq REAL_LOCAL_PERIODIC_HISTORY_VERIFIED "$RUN/history-summary.log"
fi

# Real-clock smoke uses no manual ticks and checks two actual minute periods.
gate wall-clock bash -euo pipefail -c '
  cd "$RUN/consumer"
  timeout 5m mix run "$ROOT/scripts/wall_clock_smoke.exs" "$RUN/wall-clock"
  test -f "$RUN/wall-clock/report.json"
'
grep -Fq REAL_CLOCK_LOCAL_RUNTIME_VERIFIED "$RUN/wall-clock.log"

elixir scripts/stage_hex.exs "$RUN/weld-stage"
gate weld bash -euo pipefail -c '
  cd "$ROOT/tools/maintainer"
  mix weld setup --root "$RUN/weld-stage"
  mix weld verify --artifact jarvis --root "$RUN/weld-stage"
'
elixir scripts/stage_hex.exs "$RUN/hex-stage"
gate hex bash -euo pipefail -c '
  cd "$RUN/hex-stage"
  mix deps.get
  mix hex.build
  sha256sum jarvis-*.tar
'
fi

gate visual-boundary uv run --no-project --isolated --offline --python 3.12.15 scripts/qualify_visual_probe.py "$RUN"
sha256sum -c "$RUN/locks.sha256"
sha256sum -c "$RUN/consumer-lock.sha256"
git diff --check
printf '\n========== PORTABLE QUALIFICATION COMPLETE ==========\n'
cat "$RUN/summary.txt"
cat "$RUN/workload/report.json"
