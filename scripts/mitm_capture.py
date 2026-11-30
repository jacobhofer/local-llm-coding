"""Capture OpenCode <-> llama.cpp request/response bodies that carry a system message.

Run in reverse-proxy mode so no CA cert or client-side proxy config is needed
(the backend is plain HTTP on localhost, not TLS):

    K:\\LLM\\scripts\\.venv-mitm\\Scripts\\mitmdump.exe --mode reverse:http://127.0.0.1:8080 \
        --listen-port 9453 -s K:\\LLM\\scripts\\mitm_capture.py

Then point opencode.jsonc's provider baseURL at http://127.0.0.1:9453/v1 instead
of :8080/v1. Every request/response pair that has a system-role message is
written to K:\\LLM\\scripts\\mitm-flows\\ as JSON, so you can see exactly what
OpenCode sent (tool schemas, prior turns) and count tokens against it.

Adapted from https://github.com/agardnerIT/opencode-video-content (companion
repo to https://youtu.be/FX7jcd3GYtI) - swapped forward-proxy/TLS mode for
reverse-proxy mode since the target here is a local HTTP server, not a cloud API.
"""
import json
import os
import time
from mitmproxy import http

FLOWS_DIR = r"K:\LLM\scripts\mitm-flows"

counter = 0


def request(flow: http.HTTPFlow):
    global counter
    try:
        body = json.loads(flow.request.get_text())
        messages = body.get("messages", [])
        for msg in messages:
            if msg.get("role") == "system":
                os.makedirs(FLOWS_DIR, exist_ok=True)
                counter += 1
                filename = os.path.join(FLOWS_DIR, f"{int(time.time())}_{counter}.json")
                flow.metadata["saved_filename"] = filename
                with open(filename, "w", encoding="utf-8") as f:
                    json.dump({"request": body}, f, indent=2)
                break
    except (json.JSONDecodeError, AttributeError):
        pass


def response(flow: http.HTTPFlow):
    filename = flow.metadata.get("saved_filename")
    if filename and flow.response:
        try:
            with open(filename, "r", encoding="utf-8") as f:
                data = json.load(f)
            data["response"] = {
                "status_code": flow.response.status_code,
                "headers": dict(flow.response.headers),
                "body": flow.response.get_text(),
            }
            with open(filename, "w", encoding="utf-8") as f:
                json.dump(data, f, indent=2)
        except Exception:
            pass
