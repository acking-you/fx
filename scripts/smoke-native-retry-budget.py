#!/usr/bin/env python3
"""fork(byok): an embedded runtime's retry budget, through the real native ABI.

`retry_budget_ms` bounds how long fx resends a model request after a failure
that is not the request's fault. Against a gateway that answers every request
with HTTP 503, a budget of zero ends the prompt after one request, and 1.5 s
ends it after two: the first wait is at most 1 s and the second at least
1.6 s. A budget longer than a day is refused at create, with the rule in
fx_last_error.
"""
import json
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# How long one prompt may take: the 1.5 s budget's prompt ends in about 1 s.
PROMPT_TIMEOUT_SECONDS = 30


class Unavailable(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, body):
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.reply(200, b'{"data":[{"id":"gpt-5","object":"model","owned_by":"openai"}]}')

    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        with self.server.lock:
            self.server.posts += 1
        self.reply(503, b'{"error":{"message":"the gateway is down","type":"server_error"}}')


def write_config(root, port, budget_ms):
    configuration = root / f"config-{budget_ms}.json"
    configuration.write_text(json.dumps({"home": str(root / "home"), "workspace_root": str(root / "workspace"),
        "native_tools": False, "provider": "gateway", "model": "openai/gpt-5", "api_key": "synthetic-fixture-key",
        "responses_base_url": f"http://127.0.0.1:{port}/v1", "retry_budget_ms": budget_ms}))
    return configuration


def prompt_once(binary, revision, configuration, workspace):
    """Runs one prompt and returns its answer and the text fx sent with it."""
    process = subprocess.Popen([str(binary), str(configuration), revision, "--bridge"],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    messages = queue.Queue()

    def read():
        for line in process.stdout:
            messages.put(json.loads(line))
        messages.put(None)

    reader = threading.Thread(target=read)
    reader.start()
    seen = []

    def send(number, method, params):
        process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params}) + "\n")
        process.stdin.flush()

    def answer(number, timeout):
        while True:
            value = messages.get(timeout=timeout)
            if value is None:
                raise SystemExit(f"fx closed before it answered request {number}: {process.stderr.read().strip()!r}")
            seen.append(value)
            if value.get("id") == number and "method" not in value:
                return value

    try:
        send(1, "initialize", {"protocolVersion": 1})
        assert "result" in answer(1, 10)
        send(2, "session/new", {"cwd": str(workspace)})
        session = answer(2, 10)["result"]["sessionId"]
        send(3, "session/prompt", {"sessionId": session, "prompt": [{"type": "text", "text": "Hello"}]})
        result = answer(3, PROMPT_TIMEOUT_SECONDS)
        process.stdin.close()
        assert process.wait(timeout=10) == 0
        assert not process.stderr.read()
        return result, json.dumps(seen)
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
        reader.join(timeout=10)


def check_refused(binary, revision, root):
    configuration = root / "refused-config.json"
    configuration.write_text(json.dumps({"home": str(root / "home"), "workspace_root": str(root / "workspace"),
                                         "retry_budget_ms": 86_400_001}))
    result = subprocess.run([str(binary), str(configuration), revision], capture_output=True, text=True, timeout=30)
    reason = result.stderr.strip()
    if result.returncode != 3 or not reason.startswith("InvalidRetryBudget: ") or "86400000" not in reason:
        raise SystemExit(f"native smoke did not refuse a retry budget over a day: exit {result.returncode}, {reason!r}")


def verify(binary, revision):
    server = ThreadingHTTPServer(("127.0.0.1", 0), Unavailable)
    server.daemon_threads = True
    server.lock = threading.Lock()
    serving = threading.Thread(target=server.serve_forever)
    serving.start()
    try:
        with tempfile.TemporaryDirectory(prefix="fx-native-retry-budget-") as temporary:
            root = Path(temporary)
            (root / "home").mkdir()
            (root / "workspace").mkdir()
            for budget_ms, requests in [(0, 1), (1_500, 2)]:
                with server.lock:
                    server.posts = 0
                result, seen = prompt_once(binary, revision, write_config(root, server.server_port, budget_ms), root / "workspace")
                with server.lock:
                    posts = server.posts
                if posts != requests:
                    raise SystemExit(f"retry budget {budget_ms} ms sent {posts} requests, not {requests}: {result}")
                if "HTTP 503" not in seen:
                    raise SystemExit(f"retry budget {budget_ms} ms ended without naming the gateway's 503: {seen}")
            check_refused(binary, revision, root)
    finally:
        server.shutdown()
        server.server_close()
        serving.join()
    print("Native retry budget ended a failing prompt within its bound and refused one over a day.")


if __name__ == "__main__":
    verify(Path(sys.argv[1]).resolve(), sys.argv[2])
