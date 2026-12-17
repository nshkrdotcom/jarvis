#!/usr/bin/env -S uv run --no-project --isolated --offline --python 3.12.15
"""Record measured WM-16 portable results and the independent vision outcome."""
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
             "consumer-lock", "history-summary", "wall-clock", "weld", "hex", "visual-boundary"):
    assert f"{gate}: PASS" in summary, gate
for log, marker in (
    ("workload", "SUSTAINED_WORKLOAD_VERIFIED"),
    ("workload", "TASK_STEP_WORKLOAD_VERIFIED"),
    ("local-loop", "REAL_LOCAL_WORLD_LOOP_VERIFIED"),
    ("local-loop", "TASK_RESUMPTION_VERIFIED"),
    ("local-loop", "TASK_QUESTION_ASSISTANCE_VERIFIED"),
    ("local-loop", "TASK_STEP_REVIEW_VERIFIED"),
    ("local-loop", "HOST_FRAME_VERIFIED"),
    ("local-loop", "HOST_PRESENTATION_VERIFIED"),
    ("wall-clock", "REAL_CLOCK_LOCAL_RUNTIME_VERIFIED"),
    ("history-summary", "REAL_LOCAL_HISTORY_SUMMARY_VERIFIED"),
    ("history-summary", "REAL_LOCAL_PERIODIC_HISTORY_VERIFIED"),
    ("visual-boundary", "INFERENCE_TEXT_BOUNDARY_VERIFIED"),
):
    assert marker in (run / f"{log}.log").read_text(), marker
source = "source-repair" if "source-repair: PASS" in summary else "source"
results = re.findall(r"Result:[^\r\n]+", (run / f"{source}.log").read_text())
assert results and any("84 passed" in result for result in results), "Expected 84 passing tests"
report = json.loads((run / "workload/report.json").read_text())
assert report["rounds"] == 640 and report["reviewed_operations"] == 1280
assert report["task_step_reviewed_reads"] == 640 and report["intermediate_restarts"] == 3
assert report["operation_capacity"]["retained"] == 130
assert report["task_resume_retained_counts"]["episodes"] == 64
assert report["task_question_retained_counts"] == {"open": 1, "deferred": 0, "resolved": 0}
clock = json.loads((run / "wall-clock/report.json").read_text())
assert clock["period_ms"] == 60000 and clock["elapsed_ms"] >= 120000
assert clock["accepted_summaries"] == 1 and clock["unchanged_periods"] == 1
assert clock["sqlite_restarts"] == 1 and clock["manual_ticks"] == 0
assert clock["native"] is False
assert 1000 <= clock["closed_episode_ms"] < clock["source_ttl_ms"]
assert clock["timer_admission_lag_ms"] >= 0 and clock["unchanged_period_lag_ms"] >= 0
vision = json.loads((run / "visual-report.json").read_text())
assert vision["inference_transport"] == "text_only"
assert vision["runtime_visual_dispatch"] is False and vision["synthetic_only"] is True
outcome = vision["direct_ollixir_probe"]
assert outcome in ("passed_two_synthetic_images", "not_run_no_eligible_local_model",
                   "failed_or_timed_out")
status = documents / "WORLD_MODEL_STATUS.md"
s = status.read_text()
s = s.replace("| source candidate**", "| portable fixture qualified**", 1)
s = s.replace("WM-16 source qualification is pending;", "WM-16 host gates passed;")
rows = {
    "00 Baseline": ("Q", "WM-16 portable release quality passed."),
    "01 Continuous maintenance": ("Q/P", "Accelerated workload and two real-clock periods qualified; multi-day and native soak pending."),
    "02 Local interpretation": ("Q", "Actual local episode/scan/resource regression and unattended real-clock history synthesis passed."),
    "03 Questions/acquisition": ("Q/P", "Exact-frame preparation, guarded reviewed reads and retained candidate evidence qualified."),
    "04 Goals/tasks": ("Q/P", "Task-specific next steps, prerequisite guards and question assistance qualified; readiness advisory."),
    "05 File-aware understanding": ("Q/P", "Task resource revision distinctions and excerpt invalidation qualified; native adapter pending."),
    "07 Longitudinal agent": ("Q/P", "Leased presentation cache, exact-frame review and unattended periodic synthesis qualified; multi-day and native soak pending."),
    "06 Visual context": ("Q/P", "Inert selection boundary qualified; runtime image transport blocked. Direct synthetic probe: " + outcome + "."),
    "Native presentation": ("P", "Portable presentation adapter qualified; native transport, consent, actual UI and release remain unqualified."),
    "Performance/privacy": ("Q/P", f"WM-16: {report['reviewed_operations']} reviewed operations, {report['elapsed_ms']} ms, p95 {report['round_p95_ms']} ms; multi-day/native soak pending."),
    "Package": ("Q", "Fresh WM-16 Weld and Hex construction passed."),
}
for name, (level, detail) in rows.items():
    s, n = re.subn(rf"^\| {re.escape(name)} \|.*$", f"| {name} | {level} | {detail} |",
                   s, count=1, flags=re.MULTILINE)
    assert n == 1, name
heading = "### WM-16 host qualification"
if heading in s:
    s = s[:s.index(heading)].rstrip() + "\n"
s += "\n" + heading + "\n\n" + "\n".join("- " + line for line in results)
s += ("\n- Real Git/SQLite, local cognition, periodic synthesis and task resumption passed."
      "\n- Task resumption and question assistance retained original citations across SQLite restart."
      "\n- Actual saved-read task step required exact preview confirmation and retained candidate evidence without answering the question."
      "\n- Guarded preview and late-read revocation fixtures passed."
      "\n- Scoped host frame replacement, unchanged polling, pause, restart and cache revocation passed."
      "\n- Expiring presentation cache, pinned runtime PID, blocked-runtime and store failure clearing passed."
      "\n- Current-frame saved-read preview prepared through the independent local consumer; wrong-scope and stale-frame rejection tested."
      f"\n- Real-clock smoke: {clock['elapsed_ms']} ms; episode {clock['closed_episode_ms']} ms; "
      f"timer admission lag {clock['timer_admission_lag_ms']} ms; unchanged period lag {clock['unchanged_period_lag_ms']} ms."
      "\n- Two actual minute periods, one accepted summary, no duplicate synthesis, one SQLite restart and zero manual ticks."
      f"\n- Accelerated workload: {report['task_step_reviewed_reads']} guarded reads, {report['intermediate_restarts']} intermediate restarts plus final restart; {report['synthetic_elapsed_ms']} ms simulated time."
      "\n- Weld and Hex passed; all four dependency locks unchanged."
      f"\n- Workload: {report['reviewed_operations']} operations, {report['elapsed_ms']} ms, "
      f"p95 {report['round_p95_ms']} ms, {report['operation_capacity']['retained']} retained jobs."
      f"\n- Workload task packet: {report['task_resume_evidence_count']} supporting records; "
      f"{report['task_resume_retained_counts']['episodes']} retained episodes."
      f"\n- Workload task question packet: {report['task_question_evidence_count']} supporting records."
      f"\n- Direct synthetic Ollixir probe: {outcome}; runtime visual dispatch remains blocked."
      f"\n- Evidence: `{run}`."
      "\n- Multi-day soak and native integration pending.\n")
status.write_text(s)
qual = documents / "QUALIFICATION.md"
qual.write_text(qual.read_text().replace("WM-16 source qualification is pending.",
                                        "WM-16 portable host qualification passed."))
print("WM-16 qualification recorded. Direct synthetic probe:", outcome)
