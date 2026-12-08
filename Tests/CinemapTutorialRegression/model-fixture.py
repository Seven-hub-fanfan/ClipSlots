"""Local OpenAI-compatible tool exchange, with DeepSeek-style reasoning replay."""
import json
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import sys

output = Path(sys.argv[1])
reasoning = "Fixture reasoning must survive native provider normalization."
call_id = "cinemap-fixture-tool"
shot_id = "cinemap-fixture-shot"


def tool(name, identifier, arguments):
    return {"role": "assistant", "content": None, "reasoning_content": reasoning,
            "tool_calls": [{"id": identifier, "type": "function", "function": {
                "name": name, "arguments": json.dumps(arguments)}}]}


class Model(BaseHTTPRequestHandler):
    def do_POST(self):
        try:
            request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            assert self.path == "/v1/chat/completions"
            assert self.headers.get("Authorization") is None
            assert request["model"] == "fixture-flash" and request["stream"] is False
            assert request["thinking"] == {"type": "enabled"}
            assert {"add_object", "find_assets", "shoot"}.issubset(
                row["function"]["name"] for row in request["tools"])
            messages = request["messages"]
            results = [row for row in messages if row["role"] == "tool"]
            if not results:
                assert any("验证方块" in row.get("content", "") for row in messages if row["role"] == "user")
                message = tool("add_object", call_id, {"kind": "kit:clipflow_cube", "x": 6, "z": 7})
                self.reply(200, message, "tool_calls")
                self.record({"round": "tool_request", "passed": True})
            else:
                assert [row["tool_call_id"] for row in results] == [call_id, shot_id][:len(results)]
                assistants = [row for row in messages if row["role"] == "assistant"]
                assert len(assistants) == len(results) and all(
                    row["reasoning_content"] == reasoning for row in assistants)
                # The original editor can append a human readable suffix to
                # its structured receipt. It remains a valid tool message.
                receipt, _ = json.JSONDecoder().raw_decode(results[-1]["content"].lstrip())
                assert receipt.get("ok") is not False and not receipt.get("error"), receipt
                if len(results) == 1:
                    self.reply(200, tool("shoot", shot_id, {"op": "make", "technique": "static_locked_wide",
                        "subject": [6, 7], "dur": 3, "name": "验证固定全景"}), "tool_calls")
                else:
                    self.reply(200, {"role": "assistant", "content": "已确认方块和固定全景镜头。"}, "stop")
                self.record({"round": "cube_receipt" if len(results) == 1 else "shot_receipt", "reasoning_replayed": True,
                             "receipt_fields": sorted(receipt), "passed": True})
        except (AssertionError, ValueError, KeyError, StopIteration) as error:
            self.record({"passed": False, "reason": repr(error)})
            self.reply(400, {"role": "assistant", "content": "Fixture request rejected."}, "stop")

    def record(self, row):
        with output.open("a", encoding="utf-8") as file:
            file.write(json.dumps(row, ensure_ascii=False) + "\n")

    def reply(self, status, message, finish_reason):
        body = json.dumps({"choices": [{"message": message, "finish_reason": finish_reason}]}).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


with HTTPServer(("127.0.0.1", 0), Model) as server:
    print(server.server_port, flush=True)
    server.serve_forever()
