#!/usr/bin/env -S uv run --no-project --isolated --offline --python 3.12.15
"""Record the actual WM-09 portable gates. Does not run tests or commit."""
import json
import re
import sys
from pathlib import Path

if len(sys.argv) != 3:
    sys.exit("Expected a run directory and a writable copy of the qualification documents")
documents = Path(sys.argv[2]).resolve(strict=True)
run = Path(sys.argv[1]).resolve()
summary = set((run / "summary.txt").read_text().splitlines())
for gate in ("setup", "format", "source", "workload", "real-git", "local-loop",
             "history-summary", "weld", "hex"):
    assert f"{gate}: PASS" in summary, gate
for log, marker in (
    ("workload", "SUSTAINED_WORKLOAD_VERIFIED"),
    ("local-loop", "REAL_LOCAL_WORLD_LOOP_VERIFIED"),
    ("history-summary", "REAL_LOCAL_PERIODIC_HISTORY_VERIFIED"),
):
    assert marker in (run / f"{log}.log").read_text(), marker
source = "source-repair" if "source-repair: PASS" in summary else "source"
results = re.findall(r"Result:[^\r\n]+", (run / f"{source}.log").read_text())
assert results, "Missing source test results"
report = json.loads((run / "workload/report.json").read_text())
status = documents / "WORLD_MODEL_STATUS.md"
s = status.read_text()
s = s.replace("| source candidate**", "| portable fixture qualified**", 1)
rows = {
    "00 Baseline": ("Q", "WM-09 portable release quality passed."),
    "01 Continuous maintenance": ("Q/P", "Periodic synthesis and accelerated workload qualified; native and long-duration soak pending."),
    "02 Local interpretation": ("Q", "Actual local episode/scan/resource regression and periodic historical synthesis passed."),
    "07 Longitudinal agent": ("Q/P", "Periodic evidence-bound synthesis qualified; richer cross-window continuation pending."),
    "Package": ("Q", "Fresh WM-09 Weld and Hex construction passed."),
}
for name, (level, detail) in rows.items():
    s, n = re.subn(rf"^\| {re.escape(name)} \|.*$", f"| {name} | {level} | {detail} |",
                   s, count=1, flags=re.MULTILINE)
    assert n == 1, name
heading = "### WM-09 host qualification"
if heading in s:
    s = s[:s.index(heading)].rstrip() + "\n"
s += "\n" + heading + "\n\n" + "\n".join("- " + line for line in results)
s += ("\n- Real Git/SQLite, actual local cognition and periodic synthesis passed."
      "\n- Weld and Hex passed; dependency locks unchanged."
      f"\n- Workload: {report['reviewed_operations']} reviewed operations, "
      f"{report['elapsed_ms']} ms, p95 {report['round_p95_ms']} ms, "
      f"{report['operation_capacity']['retained']} retained jobs."
      f"\n- Evidence: `{run}`."
      "\n- Accelerated fixture only; native and long-duration soak pending.\n")
status.write_text(s)
qual = documents / "QUALIFICATION.md"
qual.write_text(qual.read_text().replace("WM-09 source qualification is pending.",
                                        "WM-09 portable host qualification passed."))
print("WM-09 qualification recorded.")
