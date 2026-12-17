#!/usr/bin/env -S uv run --no-project --isolated --offline --python 3.12.15
"""Record measured WM-13 portable results and the independent vision outcome."""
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
             "consumer-lock", "history-summary", "weld", "hex", "visual-boundary"):
    assert f"{gate}: PASS" in summary, gate
for log, marker in (
    ("workload", "SUSTAINED_WORKLOAD_VERIFIED"),
    ("local-loop", "REAL_LOCAL_WORLD_LOOP_VERIFIED"),
    ("local-loop", "TASK_RESUMPTION_VERIFIED"),
    ("local-loop", "TASK_QUESTION_ASSISTANCE_VERIFIED"),
    ("history-summary", "REAL_LOCAL_HISTORY_SUMMARY_VERIFIED"),
    ("history-summary", "REAL_LOCAL_PERIODIC_HISTORY_VERIFIED"),
    ("visual-boundary", "INFERENCE_TEXT_BOUNDARY_VERIFIED"),
):
    assert marker in (run / f"{log}.log").read_text(), marker
source = "source-repair" if "source-repair: PASS" in summary else "source"
results = re.findall(r"Result:[^\r\n]+", (run / f"{source}.log").read_text())
assert results, "Missing source test results"
report = json.loads((run / "workload/report.json").read_text())
assert report["task_resume_retained_counts"]["episodes"] == 64
assert report["task_question_retained_counts"] == {"open": 1, "deferred": 0, "resolved": 0}
vision = json.loads((run / "visual-report.json").read_text())
assert vision["inference_transport"] == "text_only"
assert vision["runtime_visual_dispatch"] is False and vision["synthetic_only"] is True
outcome = vision["direct_ollixir_probe"]
assert outcome in ("passed_two_synthetic_images", "not_run_no_eligible_local_model",
                   "failed_or_timed_out")
status = documents / "WORLD_MODEL_STATUS.md"
s = status.read_text()
s = s.replace("| source candidate**", "| portable fixture qualified**", 1)
s = s.replace("WM-13 source qualification is pending;", "WM-13 host gates passed;")
rows = {
    "00 Baseline": ("Q", "WM-13 portable release quality passed."),
    "03 Questions/acquisition": ("Q/P", "Task question scope, exact drafts and reviewed candidate evidence qualified."),
    "04 Goals/tasks": ("Q/P", "Task-specific continuation and question assistance qualified; readiness advisory."),
    "05 File-aware understanding": ("Q/P", "Task resource revision distinctions and excerpt invalidation qualified; native adapter pending."),
    "07 Longitudinal agent": ("Q/P", "Task question continuity and restart qualified; long-duration soak pending."),
    "06 Visual context": ("Q/P", "Inert selection boundary qualified; runtime image transport blocked. Direct synthetic probe: " + outcome + "."),
    "Performance/privacy": ("Q/P", f"WM-13: {report['reviewed_operations']} reviewed operations, {report['elapsed_ms']} ms, p95 {report['round_p95_ms']} ms; native soak pending."),
    "Package": ("Q", "Fresh WM-13 Weld and Hex construction passed."),
}
for name, (level, detail) in rows.items():
    s, n = re.subn(rf"^\| {re.escape(name)} \|.*$", f"| {name} | {level} | {detail} |",
                   s, count=1, flags=re.MULTILINE)
    assert n == 1, name
heading = "### WM-13 host qualification"
if heading in s:
    s = s[:s.index(heading)].rstrip() + "\n"
s += "\n" + heading + "\n\n" + "\n".join("- " + line for line in results)
s += ("\n- Real Git/SQLite, local cognition, periodic synthesis and task resumption passed."
      "\n- Task resumption and question assistance retained original citations across SQLite restart."
      "\n- Actual reviewed question-bound acquisition retained evidence without answering the question."
      "\n- Weld and Hex passed; all four dependency locks unchanged."
      f"\n- Workload: {report['reviewed_operations']} operations, {report['elapsed_ms']} ms, "
      f"p95 {report['round_p95_ms']} ms, {report['operation_capacity']['retained']} retained jobs."
      f"\n- Workload task packet: {report['task_resume_evidence_count']} supporting records; "
      f"{report['task_resume_retained_counts']['episodes']} retained episodes."
      f"\n- Workload task question packet: {report['task_question_evidence_count']} supporting records."
      f"\n- Direct synthetic Ollixir probe: {outcome}; runtime visual dispatch remains blocked."
      f"\n- Evidence: `{run}`."
      "\n- Native integration and long-duration soak pending.\n")
status.write_text(s)
qual = documents / "QUALIFICATION.md"
qual.write_text(qual.read_text().replace("WM-13 source qualification is pending.",
                                        "WM-13 portable host qualification passed."))
print("WM-13 qualification recorded. Direct synthetic probe:", outcome)
