#!/usr/bin/env -S uv run --no-project --isolated --offline --python 3.12.15
"""Probe installed local vision on generated panels only; never read user images."""
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


ROOT = Path(__file__).resolve().parent.parent
RUN = Path(sys.argv[1]).resolve()
ENDPOINT = "http://127.0.0.1:11434"
OPENER = build_opener(ProxyHandler({}), NoRedirect())


def request(path, payload=None):
    data = None if payload is None else json.dumps(payload).encode()
    req = Request(ENDPOINT + path, data=data,
                  headers={"Content-Type": "application/json"})
    with OPENER.open(req, timeout=10) as response:
        return json.loads(response.read(8 * 1024 * 1024))


def remote(row):
    return any(row.get(key) for key in ("remote_host", "remote_model"))


def select_model():
    requested = os.environ.get("JARVIS_VISION_MODEL")
    rows = request("/api/tags")["models"]
    # No pulls, no aliases guessed from names, no hosted model candidates.
    rows = sorted(rows, key=lambda row: (row.get("size", 0), row.get("name", "")))
    for row in rows:
        name = row.get("name", "")
        if not name or (requested and name != requested):
            continue
        digest = row.get("digest")
        if (remote(row) or "cloud" in name.lower() or row.get("size", 0) <= 0
                or not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest)):
            continue
        try:
            info = request("/api/show", {"model": name})
        except (OSError, ValueError):
            continue
        if not remote(info) and "vision" in info.get("capabilities", []):
            return name, digest
    return None, None


model, digest = select_model()
env = os.environ.copy()
for key in ("OLLAMA_API_KEY", "OLLAMA_HOST", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY",
            "http_proxy", "https_proxy", "all_proxy", "JARVIS_PROBE_MODEL"):
    env.pop(key, None)
env["NO_PROXY"] = env["no_proxy"] = "127.0.0.1,localhost,::1"
if model:
    env["JARVIS_PROBE_MODEL"] = model
print("Synthetic vision candidate:", model or "none installed", flush=True)

# The text boundary check is required. The optional direct probe may fail or
# be unavailable without blocking the already independent text release gates.
# Nothing here enables a runtime image route or grants access to private data.
try:
    result = subprocess.run(
        ["mix", "run", str(ROOT / "scripts/visual_probe.exs")],
        cwd=RUN / "consumer", env=env, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300,
    )
    output = result.stdout
    code = result.returncode
except subprocess.TimeoutExpired as exc:
    output = exc.stdout or b""
    if isinstance(output, bytes):
        output = output.decode(errors="replace")
    code = 124
(RUN / "visual-probe-detail.log").write_text(output)
# Do not echo raw provider output; only these fixed fixture markers.
lines = set(output.splitlines())
boundary = "INFERENCE_TEXT_BOUNDARY_VERIFIED" in lines
if not boundary:
    raise SystemExit("Inference text-boundary check failed; inspect visual-probe-detail.log")
if model is None and code == 0 and "SYNTHETIC_VISION_NOT_RUN" in lines:
    outcome = "not_run_no_eligible_local_model"
elif model and code == 0 and "SYNTHETIC_LOCAL_OLLIXIR_VISION_VERIFIED" in lines:
    # A model replacement during qualification is not a qualified identity.
    outcome = ("passed_two_synthetic_images" if select_model() == (model, digest)
               else "failed_or_timed_out")
else:
    outcome = "failed_or_timed_out"
report = {"inference_transport": "text_only", "runtime_visual_dispatch": False,
          "direct_ollixir_probe": outcome, "model": model, "model_digest": digest,
          "synthetic_only": True, "exit_code": code}
(RUN / "visual-report.json").write_text(json.dumps(report, indent=2) + "\n")
print("INFERENCE_TEXT_BOUNDARY_VERIFIED")
print(json.dumps(report))
