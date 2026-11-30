# local-llm-coding

Scripts and notes from running local coding models on a 16 GB Intel Arc A770, and from measuring whether they can do real agentic coding work. The card has no CUDA, so everything runs on llama.cpp's Vulkan backend.

[SETUP-PLAN.md](SETUP-PLAN.md) is the full log: hardware, benchmarks, what worked, and what didn't.

## What I found

- **gpt-oss-20b is the default.** It runs about 2x faster than Qwen2.5-Coder-14B on both prefill and generation, and it makes real tool calls (§9, §11).
- **Tool calling decides whether a model works in an agent.** Qwen2.5-Coder-14B returned 0 of 5 structured tool calls. It wrote them as JSON text, so OpenCode never ran them. gpt-oss-20b and Qwen3-Coder-30B-A3B both got 5 of 5 (§17).
- **Aider's edit format mattered more than anything else I tried.** On the same C# task, `edit-format: whole` raised the first-try build rate from 36% (5/14) to 79% (15/19), p = 0.029 (§16).
- **A small script beat letting the model retry.** Every failed run was the same missing `using`. `fix-usings.py` finds the namespace with grep and fixed 8 of 8 failures, where aider's `--auto-test` kept guessing (§15).

## Tool-calling eval

[scripts/toolcall_test.py](scripts/toolcall_test.py) sends an OpenCode-style request with three tools (read, bash, edit) to the server on port 8080, then checks whether the reply comes back as a parsed `tool_calls` field or as plain text. I run it after every model swap.

```
python scripts/toolcall_test.py            # 3 samples, plus temperature 0 and parallel_tool_calls
python scripts/toolcall_test.py 3 2000     # reasoning models like gpt-oss need a bigger token budget
```

A model passes when every line shows `finish=tool_calls` with at least one tool call.

| Model | Structured tool calls |
|---|---|
| Qwen2.5-Coder-14B | 0/5 |
| gpt-oss-20b | 5/5 |
| Qwen3-Coder-30B-A3B | 5/5 |

## What's here

| Path | What it does |
|---|---|
| `serve-oss.ps1` | gpt-oss-20b on port 8080, the main chat and agent model |
| `serve.ps1` | Qwen2.5-Coder-14B (128K GGUF) on 8080, for work that doesn't need tools |
| `serve-ornith.ps1` | Ornith-1.5-9B on 8080, a candidate to compare against gpt-oss-20b |
| `serve-fim.ps1`, `serve-embed.ps1` | Autocomplete (8081) and embeddings (8082) servers for Continue |
| `start-all.cmd` | Starts the chat server. A `.cmd` so it runs under a Restricted execution policy |
| `ai.cmd` | Launches aider against the local server |
| `ai-feature.cmd` | One-shot feature build: aider writes it, then `fix-usings.py` builds and repairs |
| `scripts/toolcall_test.py` | The tool-calling eval above |
| `scripts/eval-reps.ps1`, `scripts/eval-ts.ps1` | Run the same aider task N times from a fixed commit and report the pass rate (C# and TypeScript) |
| `scripts/eval-agent.ps1` | Single-run version for quick A/B checks |
| `scripts/fix-usings.py` | Adds missing C# `using` directives based on build errors |
| `scripts/bench.py` | Measures prefill and generation speed separately |
| `scripts/ctx-budget.py` | Reads GGUF headers and works out how much context fits in VRAM |
| `scripts/deep.py` | Asks gpt-oss-20b a question at high reasoning effort from the shell |
| `scripts/mitm_capture.py` | mitmproxy script that captures what OpenCode sends the server |
| `conventions/` | House rules aider loads for the C# eval repo |

## Running it

These were written for one Windows machine, so paths are hardcoded to `K:\LLM` (llama.cpp b10819 Vulkan build in `K:\LLM\llama.cpp\vulkan`, models in `K:\LLM\models`). Model weights and the llama.cpp build aren't in the repo.

The aider evals ran against two of my private repos at fixed baseline commits, so they show the method but won't run as-is.

## License

[MIT](LICENSE)
