# /// script
# requires-python = "==3.12.15"
# dependencies = [
#   "hindsight-api-slim[embedded-db,local-onnx]==1.3.2",
#   "huggingface-hub",
#   "pg0-embedded==0.18.1",
#   "uvicorn",
# ]
# ///
"""Exercise the real Jarvis Hindsight client. See docs/QUALIFICATION.md."""

import argparse
import asyncio
import hashlib
import json
import logging
import os
from pathlib import Path
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from urllib.request import ProxyHandler, build_opener

ROOT = Path(__file__).resolve().parents[1]
MODEL = "qwen3:14b"
MODEL_DIGEST = "6e23a45274aa3419b5d322185219cd5220a182bb78ff1aa6bd97040229fbaf97"
EMBEDDINGS = "Xenova/all-MiniLM-L6-v2"
REVISION = "751bff37182d3f1213fa05d7196b954e230abad9"
OLLAMA = "http://127.0.0.1:11434"


def local_get(url):
    with build_opener(ProxyHandler({})).open(url, timeout=10) as response:
        return response.read(1048577)


def prepare():
    from huggingface_hub import snapshot_download

    models = json.loads(local_get(OLLAMA + "/api/tags"))["models"]
    if not any(m["name"] == MODEL and m["digest"] == MODEL_DIGEST for m in models):
        raise SystemExit("The documented local Ollama model and digest are required.")
    return Path(snapshot_download(
        repo_id=EMBEDDINGS, revision=REVISION,
        allow_patterns=["config.json", "special_tokens_map.json", "tokenizer_config.json",
                        "tokenizer.json", "vocab.txt", "onnx/model_quantized.onnx"],
    ))


def configure(name, model):
    settings = {
        "TENANT_EXTENSION": "hindsight_api.extensions.builtin.tenant:ApiKeyTenantExtension",
        "TENANT_API_KEY": secrets.token_hex(32),
        "DATABASE_URL": "pg0://" + name,
        "HOST": "127.0.0.1", "PORT": "8888", "MCP_ENABLED": "false",
        "LLM_PROVIDER": "ollama", "LLM_MODEL": MODEL, "LLM_BASE_URL": OLLAMA,
        "EMBEDDINGS_PROVIDER": "onnx", "EMBEDDINGS_ONNX_DEVICE": "cpu",
        "EMBEDDINGS_ONNX_DIMENSIONS": "384", "EMBEDDINGS_ONNX_MODEL_ID": EMBEDDINGS,
        "EMBEDDINGS_ONNX_MODEL_PATH": str(model / "onnx" / "model_quantized.onnx"),
        "EMBEDDINGS_ONNX_TOKENIZER_NAME_OR_PATH": str(model),
        "RERANKER_PROVIDER": "rrf",
    }
    os.environ.update({"HINDSIGHT_API_" + k: v for k, v in settings.items()})


def exercise(options, outage):
    # The generated FastAPI document and the published JSON can differ in
    # serialization. This isolated process owns the server under test.
    data = local_get("http://127.0.0.1:8888/openapi.json")
    if len(data) > 1048576 or json.loads(data)["info"]["version"] != "1.3.2":
        raise SystemExit("Unexpected local service schema.")
    digest = hashlib.sha256(data).hexdigest()
    print(f"Live schema {len(data)} bytes, SHA-256 {digest}", flush=True)
    if digest != "3ff19f3dab856754119e0fce80584d5d8e084d0a5e45eb1154f2601e001d1484":
        raise SystemExit("Live contract differs from the reviewed service. Check the lock and settings.")
    mix = shutil.which("mix.bat" if os.name == "nt" else "mix")
    if not mix:
        raise SystemExit("Mix is required.")
    directory = ROOT / "apps/jarvis"
    env = {**os.environ, "MIX_ENV": "test", "TRIAL_SPEC": digest}
    if options.desktop_stage:
        directory = options.desktop_stage
        env["MIX_TARGET"] = "host"
        env["TRIAL_OUTAGE_FILE"] = str(outage)
        lock = Path(__file__).with_suffix(".py.lock")
        env["TRIAL_BUILD"] = hashlib.sha256(lock.read_bytes()).hexdigest()
        selection = ["test/jarvis_profile_creation_test.exs", "--only", "hindsight"]
    elif options.all:
        selection = ["--include", "live", "--include", "slow"]
    else:
        selection = ["test/hindsight_test.exs", "--only", "live"]
    return subprocess.run(
        [mix, "test", "--warnings-as-errors", *selection],
        cwd=directory, timeout=540, check=False, env=env,
    ).returncode


async def serve(options, outage):
    import uvicorn
    from hindsight_api.server import app

    async def paired_app(scope, receive, send):
        if (scope["type"] == "http" and scope["path"].endswith("/memories/recall")
                and outage.is_file()):
            await send({"type": "http.response.start", "status": 503, "headers": []})
            await send({"type": "http.response.body", "body": b""})
            return
        await app(scope, receive, send)

    server = uvicorn.Server(uvicorn.Config(
        paired_app if options.desktop_stage else app, host="127.0.0.1", port=8888,
        access_log=False, log_config=None,
    ))
    service = asyncio.create_task(server.serve())
    try:
        while not server.started:
            if service.done():
                await service
                raise SystemExit("Hindsight startup failed.")
            await asyncio.sleep(0.1)
        return await asyncio.to_thread(exercise, options, outage)
    finally:
        server.should_exit = True
        await service


def main():
    # Do not inherit provider routes or credentials. Keep application logs
    # separate from the result, including URLs generated by embedded postgres.
    for key in list(os.environ):
        if key.startswith(("HINDSIGHT_", "OPENAI_", "ANTHROPIC_", "LITELLM_")):
            del os.environ[key]
    os.environ.update(HF_HUB_DISABLE_TELEMETRY="1", HF_HUB_DISABLE_XET="1",
                      LITELLM_LOCAL_MODEL_COST_MAP="True", DO_NOT_TRACK="1")
    logging.disable(logging.CRITICAL)
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--desktop-stage", type=Path, help="Paired Menu Nook examples/desktop test directory")
    mode.add_argument("--all", action="store_true", help="Include the other Jarvis tests, including live and slow cases")
    options = parser.parse_args()
    if options.desktop_stage:
        options.desktop_stage = options.desktop_stage.resolve(strict=True)
        case = options.desktop_stage / "test/jarvis_profile_creation_test.exs"
        if os.name != "nt" or not os.getenv("NOOK_TEST_HELPER") or "@tag :hindsight" not in case.read_text(encoding="utf-8"):
            parser.error("Use the documented Windows host stage with the paired Hindsight test and NOOK_TEST_HELPER.")
    model = prepare()
    from pg0 import Pg0

    name = "jarvis-trial-" + secrets.token_hex(8)
    configure(name, model)
    os.chdir(ROOT / "scripts")
    print(f"Starting disposable instance {name}", flush=True)
    try:
        with TemporaryDirectory(prefix="jarvis-trial-") as directory:
            return asyncio.run(serve(options, Path(directory) / "outage"))
    finally:
        Pg0(name=name).drop()
        print("Disposable database removed", flush=True)


if __name__ == "__main__":
    raise SystemExit(main())
