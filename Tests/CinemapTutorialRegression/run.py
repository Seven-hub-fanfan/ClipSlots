"""Run the native WebKit inspection app against a disposable CineMap depot."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys

suite = Path(__file__).resolve().parent
binary, target = map(lambda value: Path(value).resolve(), sys.argv[1:3])
if not str(target).startswith("/private/tmp/clipslots-cinemap-"):
    raise SystemExit("Use a new /private/tmp/clipslots-cinemap-* test directory.")
target.mkdir(parents=True, exist_ok=False)
data = target / "data"
data.mkdir()
wire = target / "model-wire.jsonl"
with (target / "model-fixture.log").open("w") as errors, subprocess.Popen(
    [sys.executable, str(suite / "model-fixture.py"), str(wire)],
    stdout=subprocess.PIPE, stderr=errors, text=True,
) as provider:
    try:
        port = int(provider.stdout.readline())
        env = {
            **os.environ, "CLIPSLOTS_CINEMAP_REGRESSION": "1", "CLIPSLOTS_CINEMAP_TRACE": "1",
            "CLIPSLOTS_DATA_DIR": str(data), "CLIPSLOTS_CONFIG_PATH": str(data / "config.toml"),
            "CLIPSLOTS_CINEMAP_REPORT": str(target / "editor.json"),
            "CLIPSLOTS_CINEMAP_TUTORIAL_SCRIPT": str(suite / "editor.js"),
            "CLIPSLOTS_CINEMAP_FIXTURE_PORT": str(port),
        }
        with (target / "native.log").open("w") as log, subprocess.Popen(
            [str(binary)], env=env, stdout=log, stderr=subprocess.STDOUT, start_new_session=True,
        ) as native:
            try:
                native_status = native.wait(timeout=250)
            except subprocess.TimeoutExpired:
                os.killpg(native.pid, signal.SIGTERM)
                raise
        if native_status != 0:
            raise SystemExit(f"Native editor failed; see {target / 'native.log'} and editor.json.")
        results = [json.loads(line) for line in wire.read_text().splitlines()] if wire.exists() else []
        if [row.get("round") for row in results] != ["tool_request", "cube_receipt", "shot_receipt"] or not all(
            row.get("passed") is True for row in results
        ) or not all(row.get("reasoning_replayed") is True for row in results[1:]):
            raise SystemExit(f"Multi-turn model check failed; see {wire}.")
        report = json.loads((target / "editor.json").read_text())
        print(f"{len(report['checks'])} native checks passed; tool request and reasoning replay passed.")
    finally:
        provider.terminate()
