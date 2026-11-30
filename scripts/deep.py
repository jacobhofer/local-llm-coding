"""
Deep-reasoning CLI for the local gpt-oss-20b server.

For work where quality matters and latency doesn't: hard bugs, algorithm design,
architecture questions, tricky refactors. Runs the model at high reasoning
effort, which produced ~49x more chain-of-thought than 'low' in testing.

Continue.dev can't pass per-request chat_template_kwargs, so this exists to
reach the setting from the shell without standing up a second server.

Usage:
    python deep.py "why does this deadlock?"
    python deep.py -f broken.py "find the race condition"
    python deep.py --effort medium "explain this design"
    python deep.py --show-reasoning "..."      # print the chain-of-thought too
    echo "some code" | python deep.py "review this"
"""

import argparse
import json
import sys
import time
import urllib.request


def main():
    p = argparse.ArgumentParser()
    p.add_argument("prompt", nargs="*", help="the question")
    p.add_argument("-f", "--file", action="append", default=[],
                   help="attach a file as context (repeatable)")
    p.add_argument("--effort", default="high", choices=["low", "medium", "high"])
    p.add_argument("--show-reasoning", action="store_true",
                   help="also print the model's chain-of-thought")
    p.add_argument("--max-tokens", type=int, default=16384)
    p.add_argument("--port", type=int, default=8080)
    p.add_argument("--model", default="local-coder")
    a = p.parse_args()

    parts = []
    for path in a.file:
        try:
            with open(path, encoding="utf-8", errors="replace") as fh:
                parts.append(f"--- {path} ---\n{fh.read()}")
        except OSError as e:
            sys.exit(f"cannot read {path}: {e}")

    if not sys.stdin.isatty():
        piped = sys.stdin.read().strip()
        if piped:
            parts.append(piped)

    question = " ".join(a.prompt).strip()
    if not question and not parts:
        sys.exit("nothing to ask - give a prompt, -f FILE, or pipe stdin")
    if question:
        parts.append(question)

    payload = {
        "model": a.model,
        "messages": [{"role": "user", "content": "\n\n".join(parts)}],
        "max_tokens": a.max_tokens,
        "temperature": 0.3,
        # The whole point of this script: reasoning effort is a per-request
        # template kwarg, not a server-level setting.
        "chat_template_kwargs": {"reasoning_effort": a.effort},
    }

    url = f"http://127.0.0.1:{a.port}/v1/chat/completions"
    req = urllib.request.Request(
        url, data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"})

    sys.stderr.write(f"[effort={a.effort}, thinking...]\n")
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=1800) as r:
            body = json.loads(r.read().decode("utf-8"))
    except urllib.error.URLError as e:
        sys.exit(f"cannot reach {url} - is the server running? ({e})")
    wall = time.perf_counter() - t0

    msg = body["choices"][0]["message"]
    usage = body.get("usage", {})

    if a.show_reasoning and msg.get("reasoning_content"):
        sys.stderr.write("\n--- reasoning ---\n")
        sys.stderr.write(msg["reasoning_content"] + "\n")
        sys.stderr.write("--- answer ---\n\n")

    # stdout gets only the answer, so this pipes cleanly into other tools.
    print(msg.get("content") or "")

    sys.stderr.write(
        f"\n[{usage.get('completion_tokens', 0)} tokens in {wall:.0f}s "
        f"= {usage.get('completion_tokens', 0) / max(wall, 0.01):.1f} tok/s]\n")


if __name__ == "__main__":
    main()
