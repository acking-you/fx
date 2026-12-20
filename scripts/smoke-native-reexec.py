#!/usr/bin/env python3
"""Run a routine command through the real native ABI and check that libfx never starts its host program."""
import json
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# fx's own binary skips the review of this command when the user's startup
# files redefine none of its words, which it learns from a shell it starts
# through a copy of itself. A library has no copy of itself to start.
ROUTINE_COMMAND = "git status --short"
COMPLETED = {"type": "response.completed", "response": {"status": "completed", "usage": {"input_tokens": 1, "output_tokens": 1}}}


def tool_call(name, arguments):
    return [
        {"type": "response.output_item.added", "output_index": 0,
         "item": {"type": "function_call", "id": "item_1", "call_id": "call_1", "name": name}},
        {"type": "response.function_call_arguments.done", "item_id": "item_1", "call_id": "call_1",
         "output_index": 0, "arguments": json.dumps(arguments)},
        COMPLETED,
    ]


class Model(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(b'{"data":[{"id":"gpt-5","object":"model","owned_by":"openai"}]}')

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if "permission_decision" in json.dumps(body.get("tools", [])):
            self.server.seen.append("review")
            events = tool_call("permission_decision", {"decision": "clear"})
        elif any(item.get("type") == "function_call_output" for item in body["input"]):
            self.server.seen.append("result")
            events = [{"type": "response.output_text.delta", "item_id": "answer", "output_index": 0,
                       "content_index": 0, "delta": "COMMAND_DONE"}, COMPLETED]
        else:
            self.server.seen.append("command")
            events = tool_call("exec_command", {"cmd": ROUTINE_COMMAND})
        reply = "".join(f"data: {json.dumps(event)}\n\n" for event in events) + "data: [DONE]\n\n"
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(reply.encode())


def run_turn(binary, revision, root, port):
    """One auto-mode turn in which the model runs ROUTINE_COMMAND; returns the marker's path."""
    marker = root / "host-started-again"
    (root / "home").mkdir()
    (root / "workspace").mkdir()
    configuration = root / "config.json"
    configuration.write_text(json.dumps({
        "home": str(root / "home"), "workspace_root": str(root / "workspace"), "provider": "gateway",
        "model": "openai/gpt-5", "api_key": "synthetic-fixture-key",
        "responses_base_url": f"http://127.0.0.1:{port}/v1",
        "environment": [{"key": "NATIVE_SMOKE_REEXEC_MARKER", "value": str(marker)}]}))
    process = subprocess.Popen([str(binary), str(configuration), revision, "--bridge"],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    messages = queue.Queue()

    def read():
        for line in process.stdout:
            messages.put(json.loads(line))
        messages.put(None)

    reader = threading.Thread(target=read)
    reader.start()

    def call(number, method, params):
        process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params}) + "\n")
        process.stdin.flush()
        while True:
            value = messages.get(timeout=30)
            assert value is not None, "Native stream closed unexpectedly"
            assert "error" not in value, value
            # A review that does not clear would ask the host; nothing here answers.
            assert value.get("method") != "session/request_permission", value
            if value.get("id") == number:
                return value["result"]

    try:
        call(1, "initialize", {"protocolVersion": 1})
        session = call(2, "session/new", {"cwd": str(root / "workspace")})["sessionId"]
        prompt = [{"type": "text", "text": "Show the git status"}]
        assert call(3, "session/prompt", {"sessionId": session, "prompt": prompt})["stopReason"] == "end_turn"
        process.stdin.close()
        assert process.wait(timeout=10) == 0
        assert not process.stderr.read()
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
        reader.join(timeout=10)
    return marker


def verify(binary, revision):
    server = ThreadingHTTPServer(("127.0.0.1", 0), Model)
    server.daemon_threads = True
    server.seen = []
    serving = threading.Thread(target=server.serve_forever)
    serving.start()
    try:
        with tempfile.TemporaryDirectory(prefix="fx-native-reexec-") as temporary:
            marker = run_turn(binary, revision, Path(temporary), server.server_port)
            # The command ran after exactly one review, in the library itself.
            assert server.seen == ["command", "review", "result"], server.seen
            assert not marker.exists(), f"libfx started its host program again with {marker.read_text().split()}"
    finally:
        server.shutdown()
        server.server_close()
        serving.join()
    print("Native routine command ran after one review without starting the host program again.")


if __name__ == "__main__":
    verify(Path(sys.argv[1]).resolve(), sys.argv[2])
