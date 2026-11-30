"""Does the model on llama-server return *structured* tool_calls for an OpenCode-style request?

An agent client like OpenCode only runs a tool when the reply carries a parsed
tool_calls field. Some models (Qwen2.5-Coder-14B, see SETUP-PLAN.md section 17)
write the call as plain-text JSON instead, which the client just displays.
Run this after every model swap, before trusting the model in OpenCode.

    python K:\\LLM\\scripts\\toolcall_test.py            # 3 samples + temp 0 + parallel
    python K:\\LLM\\scripts\\toolcall_test.py 3 2000     # reasoning models (gpt-oss) need more tokens

Pass = every line shows finish=tool_calls and tool_calls >= 1.
"""
import json
import sys
import urllib.request

URL = "http://127.0.0.1:8080/v1/chat/completions"
TOOLS = [
    {"type": "function", "function": {
        "name": "read", "description": "Read a file from the local filesystem.",
        "parameters": {"type": "object", "properties": {
            "filePath": {"type": "string", "description": "Absolute path to the file"},
            "offset": {"type": "number"}, "limit": {"type": "number"}}, "required": ["filePath"]}}},
    {"type": "function", "function": {
        "name": "bash", "description": "Run a shell command.",
        "parameters": {"type": "object", "properties": {
            "command": {"type": "string"}, "description": {"type": "string"}}, "required": ["command", "description"]}}},
    {"type": "function", "function": {
        "name": "edit", "description": "Replace exact text in a file.",
        "parameters": {"type": "object", "properties": {
            "filePath": {"type": "string"}, "oldString": {"type": "string"}, "newString": {"type": "string"},
            "replaceAll": {"type": "boolean"}}, "required": ["filePath", "oldString", "newString"]}}},
]
SYSTEM = ("You are opencode, an interactive CLI coding agent. Use the provided tools to read files, "
          "run commands and edit code. The working directory is C:\\Projects\\app.")
USER = "Read AGENTS.md in full first, then read MICROTASKS.md."
MAX_TOKENS = int(sys.argv[2]) if len(sys.argv) > 2 else 300


def run(label, **extra):
    body = {"model": "local-coder", "max_tokens": MAX_TOKENS, "tools": TOOLS,
            "messages": [{"role": "system", "content": SYSTEM}, {"role": "user", "content": USER}], **extra}
    req = urllib.request.Request(URL, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    r = json.load(urllib.request.urlopen(req, timeout=600))
    choice = r["choices"][0]
    m = choice["message"]
    calls = m.get("tool_calls") or []
    names = " ".join(f"{c['function']['name']}({c['function']['arguments'][:60]})" for c in calls)
    print(f"{label:28} finish={choice['finish_reason']:10} tool_calls={len(calls)} {names} "
          f"content={json.dumps((m.get('content') or '')[:160])}")


n = int(sys.argv[1]) if len(sys.argv) > 1 else 3
for i in range(n):
    run(f"server-default temp #{i + 1}")
run("temperature 0")
run("parallel_tool_calls=true", parallel_tool_calls=True)
