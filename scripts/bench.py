"""
Local LLM benchmark for the LM Studio / llama.cpp OpenAI-compatible endpoint.

Measures the two numbers that matter separately:
  * Prompt processing (prefill) - compute-bound. Sensitive to driver/backend (XMX, SYCL).
  * Token generation (decode)   - memory-bandwidth-bound. Sensitive to VRAM speed and quant size.

Usage:
    python bench.py                       # defaults to local-coder on port 1234
    python bench.py --model gpt-oss-20b --port 8080
"""

import argparse
import json
import statistics
import time
import urllib.request
import uuid

FILLER = (
    "The quick brown fox jumps over the lazy dog while the system processes "
    "a substantial block of context in order to measure prefill throughput. "
)


def post(url, payload, timeout=600):
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"},
    )
    t0 = time.perf_counter()
    with urllib.request.urlopen(req, timeout=timeout) as r:
        body = json.loads(r.read().decode("utf-8"))
    return body, time.perf_counter() - t0


def bench_generation(url, model, runs, max_tokens):
    """Short prompt, long output -> isolates decode speed."""
    rates = []
    for _ in range(runs):
        body, wall = post(url, {
            "model": model,
            "messages": [{"role": "user", "content":
                          "Explain Python decorators in about 250 words."}],
            "max_tokens": max_tokens,
            "temperature": 0.2,
        })
        n = body["usage"]["completion_tokens"]
        rates.append(n / wall)
    return rates


def bench_prefill(url, model, runs, target_tokens):
    """Long prompt, 1 output token -> wall time is dominated by prefill.

    Each run gets a unique random prefix. Without this, llama.cpp's KV cache
    serves the repeated prompt from memory and reports absurd rates (30k+ tok/s),
    which measures the cache rather than the GPU.
    """
    base = (FILLER * (target_tokens * 4 // len(FILLER) + 1))[: target_tokens * 4]
    rates, counts = [], []
    for _ in range(runs):
        nonce = uuid.uuid4().hex  # defeats prompt caching between runs
        body, wall = post(url, {
            "model": model,
            "messages": [{"role": "user", "content":
                          f"[session {nonce}]\n" + base +
                          "\n\nReply with exactly one word: ok"}],
            "max_tokens": 1,
            "temperature": 0.0,
        })
        n = body["usage"]["prompt_tokens"]
        counts.append(n)
        rates.append(n / wall)
    return rates, counts


def summarize(label, rates, unit="tok/s"):
    lo, hi = min(rates), max(rates)
    print(f"  {label:<22} {statistics.mean(rates):7.1f} {unit}"
          f"   (range {lo:.1f}-{hi:.1f}, n={len(rates)})")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=1234)
    p.add_argument("--model", default="local-coder")
    p.add_argument("--runs", type=int, default=3)
    p.add_argument("--gen-tokens", type=int, default=300)
    p.add_argument("--prefill-tokens", type=int, default=4000)
    a = p.parse_args()

    url = f"http://{a.host}:{a.port}/v1/chat/completions"
    print(f"\nEndpoint: {url}\nModel:    {a.model}\n")

    print("Warming up...")
    post(url, {"model": a.model,
               "messages": [{"role": "user", "content": "hi"}],
               "max_tokens": 8})

    print("\nResults")
    print("  " + "-" * 52)

    gen = bench_generation(url, a.model, a.runs, a.gen_tokens)
    summarize("Generation (decode)", gen)

    pre, counts = bench_prefill(url, a.model, a.runs, a.prefill_tokens)
    summarize("Prompt processing", pre)
    print(f"  {'':<22} prompt was {counts[0]} tokens")
    print("  " + "-" * 52 + "\n")


if __name__ == "__main__":
    main()
