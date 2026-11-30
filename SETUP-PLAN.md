# Local LLM on an Intel Arc A770 — Assessment & Setup Plan

_Audit date: 2026-09-05_

---

## 1. Hardware audit

| Component | Detail | Verdict |
|---|---|---|
| **GPU** | Intel Arc A770 **16 GB** (ASRock, `VEN_8086&DEV_56A0&SUBSYS_60101849`), 15.86 GiB VRAM confirmed via registry `qwMemorySize` | **The whole reason this is viable.** 16 GB @ ~560 GB/s |
| GPU driver | `32.0.101.6647`, dated 2025-02-27 | **Stale (~19 months).** Update — Arc compute perf improved a lot after this |
| **CPU** | Intel i5-9600K — 6 cores / **6 threads** (no HT), 3.7 GHz, AVX2, no AVX-512 | Adequate host. Bad for CPU inference |
| **RAM** | 32 GB = 4x8 GB DDR4-**2400**, dual channel (A-DIMM0/1, B-DIMM0/1) | ~38 GB/s. **~15x slower than VRAM** — see §3 |
| Board | ASRock **Z390 Extreme4**, BIOS **P1.80 (2018-09-25)** | **Predates Resizable BAR support.** See Phase 0 |
| Boot disk | C: Samsung SSD 840, SATA, 233 GB — **52.9 GB free** | Old + nearly full. Don't put models here |
| Bulk storage | K: Seagate IronWolf 12 TB **HDD** — 11.2 TB free (plus ~30 TB free across E/F/G/H/I/J) | Space is a non-issue. Speed is: ~200 MB/s cold model loads |
| OS | Windows 10 Pro 19045 | Fine |
| Installed | Node 24.18.0, git, winget, curl | |
| **Missing** | **Python** (only the Microsoft Store stub), Docker, Ollama | Python needed in Phase 3 |

---

## 2. The core constraint: no CUDA

Everything about this setup follows from one fact: **the A770 is not an NVIDIA card.** No CUDA means:

- No vLLM (standard builds), bitsandbytes, flash-attn, xformers, unsloth, or most fine-tuning stacks
- Most "just pip install and go" LLM tutorials will not apply
- **llama.cpp** — first-class Vulkan and SYCL backends, both work well on Arc
- **LM Studio** — ships a Vulkan llama.cpp runtime, works on Arc out of the box
- **IPEX-LLM** — Intel's own Arc-tuned llama.cpp/Ollama builds, usually the fastest option
- **OpenVINO GenAI** — Intel-native, fast, but requires model conversion to IR format

**The practical takeaway:** stay inside the GGUF / llama.cpp ecosystem. Everything you need for inference is there. Anything that assumes CUDA is out of scope for this box.

The good news: 16 GB of VRAM at ~560 GB/s is genuinely competitive. An RTX 4060 Ti 16 GB — the usual budget recommendation — has roughly **half** the memory bandwidth (~288 GB/s). The A770's problem was never the silicon, it was the software ecosystem, and llama.cpp closed that gap.

---

## 3. Design constraint: everything must fit in VRAM

VRAM is ~560 GB/s. System RAM here is DDR4-2400 dual channel — roughly **38 GB/s**, and the 6-thread CPU can't saturate even that.

Token generation speed is bounded by memory bandwidth over active parameters. So the moment a model spills out of VRAM onto the CPU, throughput falls off a cliff — typically 5–15x slower for a dense model.

**Budget:** ~15.9 GB VRAM total, minus ~0.7–1 GB for the Windows desktop, minus KV cache (grows with context length). Plan on **~13–13.5 GB for model weights** at a comfortable 16–32k context.

**The one exception:** Mixture-of-Experts models. A 30B MoE with 3B active parameters only reads ~3B params per token, so spilling a few expert layers to RAM costs far less than it would for a dense model. This is why the MoE models in §5 are worth considering even slightly over budget.

---

## 4. Setup plan

### Phase 0 — Foundation (do this first; it gates everything else)

**0a. Update the Arc driver.** Currently on Feb 2025. Intel shipped substantial compute/AI improvements after that. Install the Intel Arc & Iris Xe Graphics driver from Intel directly (not Windows Update), then reboot.

**0b. Resizable BAR — DONE (2026-09-05).** Enabled by Jacob in BIOS.

Post-change health check passed: the A770 enumerates with `Status: OK` and `ConfigManagerErrorCode: 0`, so the card came back clean.

Note that Windows' WMI classes cannot reliably report BAR *sizes* — `Win32_DeviceMemoryAddress` mangles 64-bit BARs and truncates large ones, so the enabled state can't be confirmed from the command line. Two ways to confirm directly:

- **Intel Arc Control → System Information** reports Resizable BAR status explicitly
- The BIOS "Re-Size BAR Support" entry

The functional confirmation comes in Phase 2: run `llama-bench` and compare against expectations in §5. With ReBAR working, an A770 should land in those ranges; if numbers come in far below, ReBAR is the first thing to re-check.

**0c. Install a real Python.** The `python` on PATH is the Microsoft Store alias stub, not an interpreter. Install Python 3.12 (`winget install Python.Python.3.12`), and watch C: — only 53 GB free.

**0d. Decide where models live.** `K:\LLM\models`. K: is an HDD, so a 12 GB model takes ~60–90 s to load cold. With 32 GB of RAM, Windows will cache it after the first load, so this only bites once per boot. Acceptable — but see §7.

---

### Phase 1 — Prove the hardware works (LM Studio)

Fastest path to a working model. LM Studio bundles a Vulkan llama.cpp runtime that detects Arc automatically.

1. Install LM Studio (`winget install ElementLabs.LMStudio`, or download from lmstudio.ai).
2. **Settings → change the models directory to `K:\LLM\models`** before downloading anything — the default is under your C: user profile, which has no room.
3. In runtime settings, confirm it selected the **Vulkan** backend and sees the A770.
4. Download **Qwen2.5-Coder-14B-Instruct, Q4_K_M** (~9 GB) as the first test.
5. Set GPU offload to **all layers**. Confirm in Task Manager → Performance → GPU that dedicated memory usage jumps by ~9 GB.
6. Note the tokens/sec it reports. **This is your baseline number** — every later decision gets measured against it.

If this works, the hardware story is settled and everything after is optimization.

---

### Phase 2 — The durable backend (llama.cpp server)

LM Studio is a good GUI but a poor automation target. For scripting and editor integration you want a plain OpenAI-compatible HTTP server.

1. Download the prebuilt Windows Vulkan release from the llama.cpp GitHub releases page (the `bin-win-vulkan-x64` asset). No build toolchain needed. Extract to `K:\LLM\llama.cpp\`.
2. Create a launcher script so you're not retyping flags:

```powershell
# K:\LLM\serve.ps1
& K:\LLM\llama.cpp\llama-server.exe `
  --model K:\LLM\models\qwen2.5-coder-14b-instruct-q4_k_m.gguf `
  --n-gpu-layers 999 `
  --ctx-size 32768 `
  --flash-attn `
  --host 127.0.0.1 --port 8080 `
  --alias local-coder
```

3. Verify with `curl http://127.0.0.1:8080/v1/models`. You now have an OpenAI-compatible endpoint at `http://127.0.0.1:8080/v1`, usable from any OpenAI SDK by pointing `base_url` at it and passing any dummy API key.
4. Benchmark properly with `llama-bench.exe -m <model>` to get clean prompt-processing and generation numbers.

**Tuning notes for this box:**

- `--n-gpu-layers 999` forces everything onto the GPU. If it OOMs, step down until it fits — never let it silently spill.
- `--flash-attn` cuts KV cache size meaningfully; keep it on.
- If context is tight, `--cache-type-k q8_0 --cache-type-v q8_0` roughly halves KV cache VRAM for a small quality cost.
- Keep `--threads` at 5–6. With 6 real cores and no hyperthreading, oversubscribing hurts.

---

### Phase 3 — Squeeze the GPU (optional; do after you have baselines)

Vulkan is the easy path but not always the fastest on Arc. Two alternatives worth benchmarking against your Phase 2 numbers:

- **llama.cpp SYCL backend** — Intel's officially supported path, uses the A770's XMX matrix engines. Historically much better at *prompt processing* (the part that matters when feeding a model large files). Requires the Intel oneAPI Base Toolkit, which is several GB — **watch C: free space**.
- **IPEX-LLM portable builds** — Intel ships prebuilt, Arc-tuned llama.cpp and Ollama zips. Often the fastest option with the least setup. Check the IPEX-LLM GitHub for current Windows releases.

Only bother if Phase 2 numbers feel slow. Measure before and after; don't switch on faith.

---

### Phase 4 — Actually use it

- **Editor autocomplete:** Continue.dev (VS Code / JetBrains) pointed at your llama.cpp endpoint. Use a small fast model for inline FIM completion (Qwen2.5-Coder-7B) and a larger one for chat.
- **Scripts and agents:** any OpenAI SDK with `base_url="http://127.0.0.1:8080/v1"`. Node 24 is already installed, so the `openai` npm package works immediately.
- **Batch work:** commit message drafting, docstring generation, changelog summarization, log triage, test scaffolding. These are where a local model earns its keep — high volume, low stakes, no per-token cost, nothing leaving the box.
- **Local RAG:** run a second llama.cpp server on a different port with an embedding model (`--embedding` flag), and index your codebase against it.

---

## 5. Model shortlist

Sizes are approximate and vary by quantizer. Anything over ~13.5 GB will not fully fit alongside a working context window.

| Model | Quant | ~Size | Fits VRAM? | Role |
|---|---|---|---|---|
| **Qwen2.5-Coder-7B-Instruct** | Q6_K | ~6.3 GB | Yes, easily | Fast inline autocomplete / FIM, long context |
| **Qwen2.5-Coder-14B-Instruct** | Q4_K_M | ~9.0 GB | Yes, comfortably | **Start here.** Best fits-with-headroom dense coder |
| **gpt-oss-20b** | MXFP4 | ~12 GB | Yes, tight | MoE (~3.6B active) — strong reasoning + tool use, fast |
| **Qwen3-Coder-30B-A3B** | Q3_K_S / IQ3 | ~13 GB | Yes, very tight | Best coding quality that still fits fully |
| **Qwen3-Coder-30B-A3B** | Q4_K_M | ~18.6 GB | Partial offload | MoE — only ~3B active, so spilling is survivable. **Benchmark it** |
| **Devstral-Small-24B** | Q4_K_M | ~14.3 GB | Marginal | Agentic-coding tuned; leaves little room for context |
| **Qwen2.5-Coder-32B** | Q4_K_M | ~19.9 GB | No — dense, too big | Would spill badly. Skip |
| **nomic-embed-text-v1.5** | F16 | ~0.3 GB | Yes | RAG embeddings — run alongside on a second port |

**Rough throughput expectations** (A770 16 GB via Vulkan — *estimates, verify with `llama-bench`*):

- 7B dense Q6: ~40–60 tok/s generation
- 14B dense Q4: ~25–40 tok/s generation
- 20–30B MoE (~3B active), fully in VRAM: ~40–70 tok/s generation
- Prompt processing under Vulkan is the A770's weaker area — expect a few hundred tok/s. SYCL / IPEX-LLM (Phase 3) is where this improves most.

---

## 6. What this machine can and can't do

### Comfortably yes

- Run 7B–14B dense coding models entirely in VRAM at genuinely interactive speed
- Run 20–30B MoE models (gpt-oss-20b, Qwen3-Coder-30B-A3B) at good speed — punching well above what the parameter count suggests
- Local code autocomplete in your editor, with no network latency and no per-keystroke cost
- Serve a persistent OpenAI-compatible endpoint for scripts, agents, and experiments
- Local RAG over private codebases — embeddings, retrieval, reranking, all on-box
- High-volume batch text work: commit messages, docstrings, summaries, classification, log triage
- 32k context on mid-size models; 64k+ on the 7B with quantized KV cache
- Complete data privacy — nothing leaves the machine, which matters for client code or anything under NDA

### Technically yes, with friction

- **Image generation** — Stable Diffusion works on Arc via OpenVINO or DirectML/SD.Next, but it's slower and fiddlier than the NVIDIA path
- **Speech** — Whisper runs fine (whisper.cpp has Vulkan support; OpenVINO also works well)
- **Larger models via aggressive quantization** — a 32B at Q3 will technically load, but quality degrades and speed suffers

### Realistically no

- **Fine-tuning.** This is the honest weak point. No CUDA means no bitsandbytes, no unsloth, no QLoRA in the usual sense. Intel's IPEX-XPU training path exists but is immature, Linux-preferred, and painful on Windows. If fine-tuning becomes a real requirement, rent a cloud GPU by the hour — it will cost less than the time spent fighting this.
- **70B+ models at usable speed.** A 70B Q4 is ~40 GB. It would run at low single-digit tok/s off system RAM. Not practical.
- **Replacing frontier models for hard agentic work.** Worth being blunt: a local 14–30B model is meaningfully weaker at multi-step reasoning, large-scale refactoring, and reliable instruction-following. The right mental model is **complement, not replacement** — local handles volume, privacy, and the "would be nice but not worth an API call" tasks; frontier models handle the hard problems.
- **Anything with a hard CUDA dependency.** Check before investing time in a project.

---

## 7. Upgrades worth considering

| Upgrade | Cost | Impact |
|---|---|---|
| **BIOS update → enable ReBAR** | Free (carries risk) | **Highest leverage** if ReBAR is currently off |
| **Arc driver update** | Free | Meaningful — 19 months of Arc AI optimization |
| **1 TB NVMe SSD** (board has M.2 slots) | ~$60–80 | Kills 60–90 s cold model loads; also relieves the 53 GB C: crunch. Best cost/benefit hardware buy |
| Faster RAM (DDR4-3200) | ~$60 | Marginal — only helps when spilling out of VRAM, which this plan avoids anyway. Low priority |
| CPU upgrade (i7-9700K / i9-9900K) | ~$80 used | Low priority for inference. Helps tokenization and lets you run more alongside |

---

## Progress

- [x] **0b — Resizable BAR enabled** (2026-09-05). Card healthy post-change.
- [x] Directory scaffolding: `K:\LLM\{models,llama.cpp,scripts}` created.
- [x] **0c — Python 3.12.10 installed** → `%USERPROFILE%\AppData\Local\Programs\Python\Python312\`. PATH ordered ahead of the Microsoft Store alias; `python`, `pip` (25.0.1), and `py` all resolve correctly in a new shell.
- [x] **LM Studio 0.4.23 installed** → `%USERPROFILE%\AppData\Local\Programs\LM Studio`
- [x] **LM Studio configured** (2026-09-05). Backup at `~\.lmstudio\settings.json.bak`:
  - `downloadsFolder` → `K:\LLM\models` (was `%USERPROFILE%\.lmstudio\models`)
  - `defaultContextLength` → **32768** (was 8192)
  - `modelLoadingGuardrails.mode` → **low**, `alwaysAllowLoadAnyway: true` (was `high` — would have blocked deliberate ~13 GB loads)
  - Removed dead runtime packs: `nvidia-cuda-avx2` (532 MB, useless on Arc) and stale `vulkan-avx2@2.31.2` (58 MB)
  - Verified persisted across an app restart
- [x] **Runtime confirmed good:** engine `llama.cpp-win-x86_64-vulkan-avx2@2.33.0` selected; `lms runtime survey` reports **Intel Arc A770 (Vulkan, Discrete) — 15.88 GiB VRAM**
- [ ] ⚠️ **0a — Arc driver STILL NOT UPDATED.** Reports `32.0.101.6647` (2025-02-27) — unchanged. `pnputil /enum-drivers` shows only that one Intel display driver in the store, so nothing newer was ever staged. Needs a retry; see note below
- [x] **Qwen2.5-Coder-14B-Instruct Q4_K_M downloaded and running** (2026-09-06) → `K:\LLM\models\lmstudio-community\Qwen2.5-Coder-14B-Instruct-GGUF\` (8.99 GB)
- [x] **BASELINE ESTABLISHED — see below**
- [ ] **Phase 2 — llama.cpp Vulkan `llama-server`** + `llama-bench` numbers

### Baseline (2026-09-06)

Loaded via `lms load qwen2.5-coder-14b-instruct --gpu max -c 32768 --parallel 1`, full GPU offload, 8.37 GiB reported model footprint, LM Studio server on port 1234.

| Metric | Result |
|---|---|
| **Generation speed** | **~25 tok/s** (23.4 / 25.3 / 25.4 across three runs) |
| Model load time (warm page cache) | 11.6–15.8 s |
| Context | 32,768 |
| Engine | `llama.cpp-win-x86_64-vulkan-avx2@2.33.0` |
| Driver at time of test | **32.0.101.6647 (Feb 2025) — still the stale one** |

**Note:** `lms load` defaults to `--parallel 4`, which allocates four KV caches. Throughput was the same but more variable (19.7–25.1 tok/s). Use `--parallel 1` for single-user work.

### Driver 32.0.101.8992 + ReBAR confirmed (2026-09-06)

Both foundation items are now closed: **ReBAR confirmed ON**, driver updated **6647 → 8992** (Sept 2026). Re-benchmarked with `scripts/bench.py`:

| Metric | Old driver (6647) | **New driver (8992)** |
|---|---|---|
| Generation (decode) | ~24.7 tok/s | **24.9 tok/s** (22.9–25.8) |
| Prompt processing (prefill) | *not measured* | **145.8 tok/s** (144.2–148.9) |
| Cold load, 8.4 GB off HDD | — | **47.8 s** |

**The driver update changed generation by nothing.** That's not entirely surprising — decode on a dense model is memory-bandwidth-bound, and no driver changes VRAM speed. At 24.9 tok/s against a ~62 tok/s theoretical ceiling (560 GB/s ÷ 9 GB of weights), we're at ~40% bandwidth efficiency, which is normal for Vulkan on Arc.

Caveat worth recording: prefill was never measured on the old driver, so the driver's effect on *that* half is unknown and now unmeasurable without rolling back. Measure both halves before making a change, not after.

### ⚠️ The real bottleneck: prompt processing at ~146 tok/s

This is the finding that matters. §5 predicted "a few hundred tok/s" for Vulkan prefill — actual is **below** that, and it's the constraint on real coding work:

- A 3,000-token file costs **~20 seconds** before the model emits its first token
- A 16k-token context would cost **~110 seconds** of prefill
- Generation at 24.9 tok/s is fine; you will spend most of your waiting time in prefill

**This makes Phase 3 the priority, not an optional tune-up.** Prefill is compute-bound matrix multiplication — exactly what the A770's XMX engines exist for, and exactly what the Vulkan backend fails to use well. SYCL / IPEX-LLM target this specific gap and are the plausible multiple-x win. Generation may improve modestly; prefill is where the headroom is.

**Benchmark harness:** `K:\LLM\scripts\bench.py` — measures decode and prefill separately, and defeats llama.cpp's prompt cache with a per-run nonce. (Without that, repeat prefill runs report ~32,000 tok/s, which measures the cache, not the GPU.) Re-run it after every backend change.

```bash
python K:\LLM\scripts\bench.py --runs 4
```

### Phase 3 RESOLVED (2026-09-06) — Vulkan wins, SYCL loses

Both backends built from llama.cpp **b10819**, same model, `llama-bench -ngl 999`:

| Backend | Prefill (pp512) | Generation (tg128) |
|---|---|---|
| SYCL | 445.5 tok/s | 20.4 tok/s |
| **Vulkan** | **528.6 tok/s** | **27.3 tok/s** |

**SYCL is slower on both** — 16% behind on prefill, 25% behind on generation. This contradicts the premise written into §4 Phase 3 above, which assumed SYCL's XMX access would win on prefill. It does not, on this hardware/driver/build combination. Vulkan's own device probe even reports `matrix cores: none` — it isn't using XMX at all and still wins.

Practical consequence: **skip SYCL, skip oneAPI, skip IPEX-LLM.** The SYCL zip bundles its own oneAPI runtime (`libiomp5md`, `libmmd`, `dnnl`), so no multi-GB toolkit install was needed to find this out — but the answer is that it isn't worth using.

### The actual win: llama-server instead of LM Studio

The real gain wasn't the backend, it was the llama.cpp **version**. LM Studio bundles engine `2.33.0`; b10819 is far newer. Same `bench.py`, same 3,000-token prompt, same GPU:

| Server | Prefill | Generation |
|---|---|---|
| LM Studio (Vulkan 2.33.0) | 145.8 tok/s | 24.9 tok/s |
| **llama-server (Vulkan b10819)** | **377.9 tok/s** | **26.8 tok/s** |
| | **≈2.6x faster** | +8% |

That closes the bottleneck identified above: a 3,000-token file now costs **~8 s of prefill instead of ~20 s**.

**Recommended setup going forward:**

- **`K:\LLM\serve.ps1`** — the primary backend. OpenAI-compatible at `http://127.0.0.1:8080/v1`
- **LM Studio** — keep it, but for model browsing/downloading and quick GUI chats, not as the serving engine

```powershell
K:\LLM\serve.ps1
```

Note `llama-bench` pp512 (528) and `bench.py` prefill (378) are not directly comparable — different prompt lengths, plus HTTP and tokenization overhead in the latter. The LM Studio vs llama-server row above *is* apples-to-apples: identical harness, identical prompt.

### Phase 4a — Continue.dev wired to llama-server (2026-09-06)

- VS Code found at `C:\Program Files\Microsoft VS Code` (no extensions were installed)
- Installed **Continue v2.0.0** (`code --install-extension Continue.continue`)
- Config written to `%USERPROFILE%\.continue\config.yaml`

```yaml
models:
  - name: Qwen2.5-Coder-14B (local)
    provider: openai
    apiBase: http://127.0.0.1:8080/v1
    apiKey: unused
    model: local-coder
    roles: [chat, edit, apply]
```

Verified end to end: YAML parses, and the endpoint answers both **streaming (SSE)** and non-streaming chat completions. llama-server's own timings in the stream response confirm 26.3 tok/s, matching the benchmark.

### Phase 4b — Autocomplete (FIM) added (2026-09-06)

**Qwen2.5-Coder-1.5B *BASE*** Q6_K (1.2 GB) from `QuantFactory/Qwen2.5-Coder-1.5B-GGUF`, serving on port 8081.

Base, not instruct, on purpose: fill-in-the-middle is a base-model capability and instruct tunes do it noticeably worse. Note the `-Instruct` variants dominate HF search results for this model — the base repos are the minority, so pick carefully.

Verified against llama.cpp's `/infill` endpoint. Given a `fibonacci` stub as prefix and `print(fibonacci(10))` as suffix, it correctly returned `else: return fibonacci(n-1) + fibonacci(n-2)`.

| Metric | Result |
|---|---|
| **FIM latency** | **~220 ms** (0.219 / 0.221 / 0.222 / 0.271 s; one 2.0 s cold outlier) |
| VRAM, 14B + 1.5B | **14.68 GB** of 15.88 GB (13.19 + 1.49) |

220 ms is well inside the budget for keystroke-pause latency.

⚠️ **VRAM headroom is now ~1.2 GB.** Running both servers is close to the ceiling. Raising either context size, or loading a larger chat model, will require dropping the other server first.

### Phase 4c — Embeddings server added (2026-09-06)

**nomic-embed-text-v1.5 F16** (262 MB) on port 8082, powering Continue's `codebase` retrieval provider.

F16 rather than the Q4_K_M copy LM Studio bundles: embeddings are dense vectors compared by cosine similarity, so quantization noise degrades retrieval more visibly than it degrades generation. At 262 MB the precision is effectively free.

Verified beyond just "it returns 768 numbers" — wrong pooling produces plausible-looking but useless vectors with no error, so semantic ordering was checked directly:

| Comparison | Cosine similarity |
|---|---|
| Query vs. genuinely related code | **0.605** |
| Query vs. similar-but-different code | 0.565 |
| Query vs. unrelated SQL | **0.401** |

Correct ordering confirms `--pooling mean` is right for this model.

### Running it

```powershell
K:\LLM\start-all.ps1      # all three, skips any already running
```

| Port | Model | Continue roles | VRAM |
|---|---|---|---|
| 8080 | Qwen2.5-Coder-14B Q4_K_M | chat, edit, apply | 13.19 GB |
| 8081 | Qwen2.5-Coder-1.5B Q6_K (base) | autocomplete | 1.49 GB |
| 8082 | nomic-embed-text-v1.5 F16 | embed | 0.27 GB |

All three must be running or Continue shows connection errors.

### ⚠️ VRAM is now effectively full

**15.22 GB of 15.88 GB in use — about 0.66 GB free (96% utilized).**

This works, but there is no slack left. Consequences to keep in mind:

- Another GPU-hungry app (a hardware-accelerated browser with many tabs, a game, a video editor) can push this into VRAM exhaustion, at which point llama.cpp will either fail to allocate or spill to system RAM at ~38 GB/s and crawl.
- Trying a larger chat model from §5 (gpt-oss-20b at ~12 GB, Qwen3-Coder-30B-A3B) requires stopping the 14B server first.
- Raising any context size needs headroom that isn't there.

## §8 Reclaiming VRAM to run heavier models (2026-09-06)

Goal: maximize VRAM available to models rather than give capability back.

### Where the 15.9 GB was actually going

| Process | MB | |
|---|---:|---|
| llama-server (14B chat) | 13,507 | |
| llama-server (1.5B FIM) | 1,529 | |
| llama-server (embeddings) | 273 | |
| **dwm** (desktop compositor) | **250** | non-LLM |
| claude | 112 | non-LLM |
| explorer | 67 | non-LLM |
| csrss | 35 | non-LLM |
| SystemSettings | 33 | non-LLM |
| LM Studio | 31 | non-LLM |
| SearchApp | 27 | non-LLM |
| Other background apps | 78 | non-LLM |
| **Total** | **15,938** | of 16,261 MB |

Non-LLM total: **~633 MB.** Real, but modest — the dominant cost was elsewhere.

### Lever 1 — Quantize the KV cache ✅ APPLIED

The 14B was using 13,507 MB while its weights are only 8,573 MB. The gap was **~4.8 GB of KV cache** at 32k context. Adding `--cache-type-k q8_0 --cache-type-v q8_0`:

| | Before | After |
|---|---|---|
| 14B server VRAM | 13,507 MB | **11,586 MB** |
| Generation | 26.8 tok/s | **26.9 tok/s** |
| Prompt processing | 377.9 tok/s | **387.0 tok/s** |

**1.9 GB freed at zero measurable cost**, same 32k context. Output quality spot-checked and fine. Now baked into `serve.ps1`.

Do *not* push on to `q4_0` — it saves more but visibly degrades long-context recall. q8_0 is the sweet spot.

**Total after this change: 14,021 MB used, ~2,240 MB free.**

### Lever 2 — Move the desktop to the iGPU (biggest remaining win)

The i5-9600K has **Intel UHD Graphics 630** (it's a K, not a KF), but `Get-PnpDevice -Class Display` shows only the A770 — the iGPU is **disabled in BIOS**, which is the Z390 default when a discrete card is fitted.

Enabling it makes the A770 a **headless compute card**:

1. BIOS → **IGPU Multi-Monitor** → *Enabled* (ASRock puts this under Advanced → Chipset Configuration)
2. Plug the monitor into the **motherboard's** HDMI/DP, not the A770
3. Set Windows' primary display to the iGPU

This migrates dwm, explorer, csrss, VS Code, browsers and every other UI process onto the iGPU, which uses system RAM. Worth **~600 MB of VRAM**, and more importantly it removes the *contention* risk — no browser tab or video can ever squeeze the models again.

Cost: the iGPU carves ~1–2 GB out of system RAM (you have 32 GB), and desktop responsiveness drops slightly. For a machine being used as an inference box, a clear trade.

### Lever 3 — Trim what doesn't need to be there

- **LM Studio (31 MB)** — no longer the serving backend. Close it; launch only when browsing models.
- **Other background apps (78 MB)** — anything idle that still holds a GPU context. Stop it or disable autostart.
- Disable hardware acceleration in Electron apps you keep open (VS Code: `"disable-hardware-acceleration"` in the command palette).

### What this buys

| Configuration | Free VRAM | Chat-model budget |
|---|---|---|
| Original | ~0.3 GB | 8.4 GB |
| + KV cache q8_0 ✅ | **~2.2 GB** | **~10.3 GB** |
| + iGPU offload | ~2.9 GB | **~11 GB** |
| + iGPU, chat server only | ~2.9 GB | **~13.5 GB** |

At ~13.5 GB the shortlist in §5 opens up: **gpt-oss-20b** (MXFP4, ~12 GB) or **Qwen3-Coder-30B-A3B** at Q3/IQ3 (~13 GB) both become viable — and both are MoE, so they generate *faster* than the current dense 14B despite being larger.

---

## §9 Three-way model benchmark (2026-09-06)

`llama-bench -ngl 999`, Vulkan b10819, all fully GPU-resident.

| Model | Size | Active params | Prefill (pp512) | Generation (tg128) |
|---|---|---|---|---|
| Qwen2.5-Coder-14B Q4_K_M (dense) | 8.37 GiB | 14.8 B | 528.6 | 27.3 |
| **gpt-oss-20b MXFP4 (MoE)** | 11.27 GiB | ~3.6 B | **1013.7** | **62.1** |
| Qwen3-Coder-30B-A3B UD-Q3_K_XL (MoE) | 12.85 GiB | ~3.3 B | **214.6** | 56.4 |

### gpt-oss-20b wins outright

Roughly **2× the 14B on both axes** while being a larger model. A 3,000-token file prefills in ~3 s instead of ~8 s.

### Qwen3-Coder-30B's prefill is the surprise

56.4 tok/s generation is fine — MoE doing its job. But **214.6 tok/s prefill is 4.7× slower than gpt-oss-20b** and worse than the much smaller dense 14B. Two compounding causes:

1. **MoE prefill is not cheap like MoE decode.** With a 512-token batch, different tokens route to different experts, so prefill effectively touches most of the 30B — while decode touches only ~3.3B. The MoE advantage largely evaporates during prefill.
2. **Q3_K unpacking is expensive on Vulkan.** MXFP4 has efficient kernels; Q3_K's more complex dequantization dominates when there are no matrix cores to hide it (`matrix cores: none`).

Practical cost: a 3,000-token file takes **~14 s** to prefill vs ~3 s on gpt-oss-20b. For coding work where you paste files, that is the dominant latency.

### Verdict

**gpt-oss-20b is the performance winner and the recommended default chat model.** Qwen3-Coder-30B is only worth using if its code quality proves clearly better in practice — its prefill penalty is severe and paid on every request.

Quality was *not* measured here; these are throughput numbers only. Qwen3-Coder is code-specialized where gpt-oss-20b is a strong generalist reasoner, so a real head-to-head on representative tasks is the only way to settle it.

---

## §10 Storage: do NOT move models to the SSD (2026-09-06)

Measured with `winsat disk -seq -read`:

| Drive | Sequential read |
|---|---|
| C: Samsung SSD 840 (SATA, 2012) | **184.4 MB/s** |
| K: Seagate IronWolf 12 TB (HDD) | **211.9 MB/s** |

**The HDD is faster than the SSD.** The 840 is a 2012-era TLC drive at 82% capacity; old SATA SSDs degrade badly on aged data and when near-full. Moving the 33.9 GB of models to `C:\AI` would make cold loads *slower* and leave C: at ~8 GB free.

Models stay on `K:\LLM\models`. The NVMe recommendation in §7 still stands (3,000+ MB/s) — but this particular SSD is not an upgrade path.

---

## §11 gpt-oss-20b promoted to primary chat model (2026-09-06)

Serving from `K:\LLM\serve-oss.ps1` on port 8080, replacing Qwen2.5-Coder-14B.

### Real-world API benchmark (`bench.py`, 3,000-token prompt)

| | Qwen2.5-Coder-14B | **gpt-oss-20b** |
|---|---|---|
| Generation | 26.9 tok/s | **46.2 tok/s** (1.7×) |
| Prompt processing | 387.0 tok/s | **846.1 tok/s** (2.2×) |

A 3,000-token file now prefills in ~3.6 s, down from ~7.8 s.

### Verification performed

| Check | Result |
|---|---|
| Reasoning separation (non-streaming) | ✅ `content` clean, CoT in `reasoning_content` |
| Reasoning separation (**streaming**) | ✅ 102 chunks, reasoning in separate deltas |
| Tool calling | ✅ `finish_reason: tool_calls`, correct fn + args |
| Code quality (LRU cache) | ✅ hash map + doubly-linked list, `__slots__`, validation |
| Reasoning correctness | ✅ bat-and-ball riddle answered 0.05, not 0.10 |
| FIM server unaffected | ✅ correct `is_prime` with sqrt bound |
| Embeddings unaffected | ✅ 768 dims |

### Two settings this forced

1. **`--reasoning-format deepseek`** — without it, gpt-oss's chain-of-thought lands in `message.content` and Continue renders raw thinking in the chat pane.
2. **Continue `maxTokens` 4096 → 8192** — reasoning is billed against the *same* completion budget. Measured at **~43% of output tokens** on a hard prompt, so 4096 leaves only ~2,300 for the answer and risks truncating longer code.

### Final VRAM

| Process | MB |
|---|---:|
| gpt-oss-20b (8080) | 11,667 |
| Qwen2.5-Coder-1.5B FIM (8081) | 1,526 |
| nomic-embed (8082) | 244 |
| desktop + apps | 725 |
| **Total** | **14,162 of 16,261 (2,099 MB free)** |

Headroom actually *improved* versus the 14B stack, because gpt-oss's KV cache is smaller.

### Launching

```
K:\LLM\start-all.cmd
```

A `.cmd` wrapper is required: PowerShell's execution policy here is **Restricted** (Windows 10 client default), which blocks `.ps1` files. The batch file invokes PowerShell with a per-process `-ExecutionPolicy Bypass` — no system-wide security change was made.

To fall back to the 14B, swap `serve-oss.ps1` for `serve.ps1` in `start-all.cmd`.

### Known cosmetic quirk

gpt-oss-20b emits **non-breaking hyphens** (U+2011) in prose — "fully‑working", "hash‑table". Harmless, and it does not affect code blocks, but it can look odd on paste and will not match a plain `-` in search.

---

## §12 Quality mode — high reasoning effort (2026-09-06)

Answers the "heavy reasoning when I don't care how long it takes" requirement **without a second model or more VRAM**. gpt-oss-20b takes a per-request `reasoning_effort`:

| Effort | Chain-of-thought | Total tokens |
|---|---|---|
| `low` | 150 chars | 867 |
| `medium` (default) | — | — |
| `high` | **7,306 chars** (49× low) | 2,307 |

Continue can't pass per-request `chat_template_kwargs`, so `K:\LLM\scripts\deep.py` reaches it from the shell:

```bash
python K:\LLM\scripts\deep.py "why does this deadlock?"
python K:\LLM\scripts\deep.py -f broken.py "find the race condition"
python K:\LLM\scripts\deep.py --show-reasoning --effort high "..."
echo "some code" | python K:\LLM\scripts\deep.py "review this"
```

Answer goes to stdout, diagnostics to stderr, so it pipes cleanly. Measured on a real file: 3,328 tokens in 62 s at 53.6 tok/s.

**Use Continue for interactive work, `deep.py` for hard problems.** Same server, same VRAM — only the thinking budget changes.

⚠️ **Treat its output critically.** Asked to review `serve-oss.ps1`, it flagged 10 "risks", of which several were wrong for this machine — it warned that `--flash-attn`, `--cache-type-k q8_0`, and `--reasoning-format` might be unsupported, when all three are verified working here. It could not know that, but it illustrates the failure mode: a confident, well-formatted list where some entries are speculation. It did land one genuine catch (no port-collision check). A local 20B is a useful assistant, not an authority.

---

## §13 Building features — Aider agentic loop (2026-09-06)

Continue is for chat and inline edits. **Aider is the tool that actually builds things** — it reads files, writes edits, and commits to git in a loop.

Installed `aider-chat 0.86.2`. Config at `%USERPROFILE%\.aider.conf.yml`, launcher at `K:\LLM\ai.cmd`.

```bash
K:\LLM\ai.cmd                                              # interactive
K:\LLM\ai.cmd src\deck.js src\scoring.js                   # scope to files
K:\LLM\ai.cmd --message "add a discard pile" src\deck.js   # one-shot
```

The launcher sets `OPENAI_API_BASE`/`OPENAI_API_KEY` for litellm and fails fast with a clear message if port 8080 isn't up.

### Verified: it builds working features

Two consecutive cross-file features on a 2-file Python task tracker, each committed by Aider and then **executed to confirm correct behavior**:

| Task | Result |
|---|---|
| Add due dates + `overdue` subcommand | ✅ correct. Past-due listed, future not, no-due not. JSON stayed **backward compatible** — old tasks have no `due_date` key |
| Add `stats` subcommand | ✅ correct. Total 3 / completed 1 / pending 2 / overdue 1, all accurate |

The first touched both files coherently: dataclass field, `to_dict`/`from_dict`, the `add()` signature, a new CLI option, and a new subcommand with `try/except` around `date.fromisoformat`. That is real work, not autocomplete.

### This is also the answer to §12's long-context question

Aider sends a **tree-sitter repo map** plus only the files in play — not the whole codebase. That's why `map-tokens: 1024` works on a large repo and why a 500k-token window isn't needed to build in one. Retrieval-shaped context beats brute-force context on this hardware, and it's the reason the 1M-context problem is worth sidestepping rather than solving.

### Honest calibration

**Works:** well-scoped single-purpose features, 1–3 files, where you can state the change concretely.

**Expect trouble with:** ambiguous requests, large refactors spanning many files, and anything needing sustained multi-step planning. Rook is ~11,150 files — far harder than this test, and the repo map matters much more there.

**Always review the diff.** `auto-commits` is on precisely so this is cheap:

```bash
git diff HEAD~1          # review what it did
git reset --hard HEAD~1  # undo cleanly
```

`auto-lint` and `auto-test` are **off** deliberately — see §14, where this was tested rather than assumed.

---

## §14 Real-codebase trial — fabula-ultima-combat (2026-09-06)

Repos cloned to `K:\Development\`: `salt-and-lamp-godot` (Godot, 238 GDScript + 74 C#), `fabula-ultima-combat` (C#/React, 189 files), `card-game` (Godot, 2.1 GB — mostly assets and history).

Trial ran on **fabula-ultima-combat** because it has the strictest verification available: `TreatWarningsAsErrors=true`, `EnforceCodeStyleInBuild=true`, net10.0, and a real test suite. Installed .NET SDK 10.0.400 (runtime was present, SDK was not).

**Baseline: build clean, 999 tests passing** (943 rules + 38 persistence + 18 api).

Work was done on branch `local-llm-experiment`, never on main.

### Task: add a `SeededRoller` to the dice engine, plus tests

### What the model got right

The implementation was genuinely good — matched house style without being told:

- `sealed class`, matching the file's other rollers
- XML docs with `<see cref="..."/>`, explaining *why* it exists alongside `SequenceRoller`
- Read-only `Seed` property as asked
- Argument validation reproducing `CryptoRoller`'s exact exception message
- Correct `_random.Next(1, faces + 1)`
- Five sensible tests: same-seed determinism, different-seed divergence, range bounds, non-exhaustion

### What it got wrong

**The build failed with 9 errors — all one cause.** `DiceTests.cs` used `DieSize` without importing `FabulaUltima.Domain`, where it's declared. It also added `using System;` and `using System.Linq;`, redundant under `ImplicitUsings`.

The sibling test files in that very folder all import `FabulaUltima.Domain` on line 1.

### `--auto-test` made it worse, measurably

Enabling `--auto-test` with `dotnet build` produced **three commits and never converged**:

| Commit | Change | Outcome |
|---|---|---|
| `b448360` | original | missing import |
| `f3dcc9e` | added `using FabulaUltima.Rules.Dice;` | **hallucinated namespace** |
| `5880e1f` | removed it again | back to broken |

The retry loop gave the model more chances to *guess*, not more information.

### What actually worked

Adding the file that **defines** the symbol (`src/FabulaUltima.Domain/Primitives.cs`) to the chat and asking for that one change. **Correct on the first try.**

Final state: **build clean (0 warnings, 0 errors), 1,004 tests passing** — the 999 baseline plus 5 new ones.

### The operating rule this produced

> **gpt-oss-20b cannot reliably infer which namespace or module a symbol lives in from the repo map alone. Name the defining file explicitly.**

```bash
K:\LLM\ai.cmd tests\FooTests.cs src\Domain\Primitives.cs
```

Corollary: **verify with a real build, never by reading the diff.** The generated code *looked* correct — good style, sound logic, plausible imports. Only the compiler caught it. On a repo with weaker gates than this one, that error would have shipped.

### Calibration

| | |
|---|---|
| Writing idiomatic code in-house-style | **Good** — genuinely matched conventions |
| Designing a small API + tests | **Good** |
| Knowing where symbols live in a large repo | **Poor** — the main failure mode |
| Self-correcting from build errors | **Poor** — spirals rather than converges |

Usable for real work on this codebase, but it is a **power tool with a kickback**, not an autonomous agent. Scope tightly, hand it the files it needs, build after every change.

### Branch left for review

```bash
cd K:\Development\fabula-ultima-combat
git diff main..local-llm-experiment    # net: +112 lines, 2 files
git checkout main                      # discard by deleting the branch
```

History is messy (4 commits, two of them failed fix attempts). Squash if keeping.

---

## §15 Measured pass rate, and the fix (2026-09-06)

§14 drew conclusions from single runs. This measures properly: the identical task, from the identical baseline commit, repeated — scored on whether `dotnet build` passes unaided and whether the 999-test suite stays green.

### The model alone: ~36%

Across 14 valid runs (`scripts/eval-reps.ps1`), gpt-oss-20b produced a first-try passing build **5 times out of 14**.

The failures were remarkably uniform: **every single one was the same missing `using FabulaUltima.Domain;`** in the newly created test file. Never wrong logic, never a bad API, never a broken test — the `SeededRoller` implementation and all five tests were correct every time. One mechanical line, dropped on ~64% of runs, while a file open in its own context showed that exact import on line 3.

### The pipeline: 100%

With `scripts/fix-usings.py` in the loop:

| Batch | First-try | After repair | Suite |
|---|---|---|---|
| 5-rep final | 2/5 (40%) | **5/5 (100%)** | green 5/5 |
| 2-rep validation | 1/2 | 2/2 | green 2/2 |
| Standalone branch replay | 0/3 | 3/3 | green |

**Repair has resolved 8 of 8 failures it has seen**, with the test suite green every time.

### Why a script beats a retry

aider's `--auto-test` was tried first and made things *worse*: three commits, a hallucinated namespace, and no convergence. The retry loop gave the model more chances to **guess**. A compiler error naming a missing symbol plus a greppable repo is enough to **derive** the answer — no sampling, no variance. `fix-usings.py` refuses rather than guesses when a symbol is ambiguous or undeclared.

### Use it

```bash
K:\LLM\ai-feature.cmd "add a discard pile to the deck model" src\deck.cs
```

Generate → build → repair → rebuild. Still review `git diff HEAD~1`; `git reset --hard HEAD~1` undoes it.

### Limits worth respecting

- Fixes **missing imports only** — 100% of observed failures, but that is one failure mode on one task in one repo. Wrong logic or bad API usage would not be caught, and the script reports rather than papering over anything it cannot derive.
- Measured on C#. The same idea would need reimplementing per language.
- **A 36% first-try model is not "good."** This works because the failure is narrow, identical, and detected perfectly by a compiler in seconds. That will not hold for every task shape.

### Harness bugs found along the way (five)

Recorded because each produced a *plausible* number rather than an obvious error:

1. **aider hangs after `--message` completes** — 21 min at 0% CPU with no connection to the model server. Its work was already committed. Needs a watchdog. (aider's bug; the rest are mine.)
2. **`Start-Process -ArgumentList` mangled the task string** (it contains `[1,size]`) — aider silently received nothing, and an untouched repo builds fine, so it reported **five 0-minute PASSes**. Fixed by keeping the `&` call operator.
3. **No "did it write anything" guard** — the only reason #2 was caught. `Wrote = no` now scores as failure.
4. **PowerShell 5.1 `.Count` on a scalar** returns nothing — summary printed `/1 (0%)` for a passing run. Needs `@(...)`.
5. **`fix-usings.py` edits the working tree without committing**, so the next run's `git checkout -b` aborted and it silently continued on the *previous* run's repaired tree — reporting a fast bogus 80%/100%. Now resets hard and **refuses to run unless HEAD matches the baseline and the tree is clean.**

The common thread: validating output instead of preconditions. Each run now asserts it can measure honestly before it measures at all.

---

## §16 `edit-format: whole` doubles the first-try rate (2026-09-06)

The one config lever that turned out to matter. aider defaults to `diff`, where the model emits search/replace blocks that must match existing text exactly. `whole` has it rewrite entire files.

Same task, same baseline commit, same harness, scored on an unaided `dotnet build`:

| Edit format | First-try | Rate |
|---|---|---|
| `diff` (default) | 5/14 | **36%** |
| **`whole`** | **15/19** | **79%** |

**Fisher two-tailed p = 0.029** — significant, and roughly double the success rate for one flag.

Set in `%USERPROFILE%\.aider.conf.yml`.

### Why this one is believable and `map4096` was not

`map4096` looked like a win at 1/1. This was taken to ~20 runs per arm *because* 4/5 vs 2/5 came back at p = 0.524 — indistinguishable from chance. The effect only became real once the sample was large enough to see it. Same discipline, opposite outcome.

Plausible mechanism, held loosely: every observed failure was a **newly created** file missing an import. Producing the whole file as one unit seems to compose the header more reliably than stitching an edit into a target the model cannot see.

### Trade-off

`whole` re-emits entire files: more output tokens, slower on large ones. Fine for the ~200-line files tested. On a 2,000-line file, expect truncation risk and slow edits — drop back per session with `ai.cmd --edit-format diff`.

### Where the pipeline now stands

| Stage | Rate |
|---|---|
| Model alone, `diff` | 36% |
| Model alone, `whole` | **79%** |
| + `fix-usings.py` repair | **100%** (8/8 failures repaired, suite green every time) |

The repair layer is now a **backstop for ~21%** rather than the mechanism carrying a 64% failure rate. Both still earn their place: `whole` reduces how often the model fails, the script guarantees the failures that remain get caught.

**Naming gotcha:** the FIM model's alias must contain `qwen2.5-coder`. Continue picks the FIM prompt template from the model name, and a wrong template produces garbage completions rather than an obvious error.

Remaining Phase 0/1 work is roughly an hour, most of it downloads.

**Watch C: free space.** The two installs consumed ~8.3 GB, dropping C: from 52.9 GB to **44.6 GB free**. This is the binding constraint on Phase 3 — the Intel oneAPI Base Toolkit needed for the SYCL backend is several GB on its own. Keep every model on `K:\LLM\models`.

---

## §17 Long context for OpenCode — and why A4 still failed (2026-09-13)

Goal: give OpenCode's `local-coder` (Qwen2.5-Coder-14B via `serve.ps1`) more than 32k of context. That way a file like `FabulaUltima.Api/Program.cs` fits next to OpenCode's ~9.5k-token system prompt. The file is 71 KB: ~15k tokens raw, ~26k as OpenCode's read tool presents it.

### The capping was metadata, not flags

The lmstudio-community GGUF declares `qwen2.context_length = 32768` and has no `rope.scaling` keys. llama-server caps each slot at `context_length` alone, so no `--rope-scaling` flag could ever lift it.

Unsloth's `Qwen2.5-Coder-14B-Instruct-128K-GGUF` is the same model at the same Q4_K_M, with an identical chat template. It declares 131072 plus YaRN (factor 4, original 32768). With this file the "capping" line is gone and `n_ctx_slot = 65536`.

### VRAM: 65536 fits, 131072 doesn't

| At `-c 65536`, q8_0 KV, 49/49 layers on GPU | MiB |
|---|---:|
| Weights | 8,148 |
| KV cache (~102 MiB per 1k tokens) | 6,528 |
| Compute | 165 |
| **Total, of 15,488 free** | **14,841** |

That leaves ~650 MiB spare, with nothing in shared memory. The startup warning `common_fit_params: failed to fit params ... n_gpu_layers already set by user to 999, abort` is expected: `--fit` wants a 1024 MiB margin. "abort" only means the auto-fit step gives up adjusting; the server still loads and runs normally.

131072 needs 13 GiB of KV. With `--n-gpu-layers auto` it does start: 32/49 layers on GPU, 7.5 GiB of weights + KV in system RAM, 19 GB of host RAM used. But it decodes at **7.5 tok/s** even on short prompts, so it isn't usable.

### The 128K file scales attention twice — fixed

The Unsloth file also bakes in `rope.scaling.attn_factor = 1.1386`, which is YaRN's attention-magnitude term (0.1·ln 4 + 1). This llama.cpp build applies that key as a raw multiplier *and* adds YaRN's own identical term.

Measured with llama-perplexity on this repo's C#: paired runs on the same tokens, same KV/FA settings.

| Configuration | PPL @ 4k (8 chunks) | PPL @ 32k (tokens 16k–32k) |
|---|---|---|
| Old non-YaRN file | 3.302 | 2.551 |
| New file, plain RoPE, attn_factor 1.0 | 3.303 | — |
| Old file + injected attn_factor 1.1386 | 3.356 | — |
| New file, YaRN ×4, attn_factor 1.0 | 3.357 | — |
| **New file as shipped (×4 + baked key)** | **3.521 (+6.6%)** | **2.689 (+5.4%)** |
| **New file, ×2, attn_factor 1.0 ← `serve.ps1`** | **3.315 (+0.4%)** | **2.544 (−0.3%)** |

How to read the table:
- The first two rows match, so the two quants have effectively the same weights.
- The third row shows the baked key alone costs 1.6%.
- The shipped-vs-fixed gap and the ×2-vs-×4 gap each held on 8/8 chunks.

`serve.ps1` now does two things:
- It passes `--override-kv qwen2.rope.scaling.attn_factor=float:1.0`.
- It derives `--rope-scale` from `-Ctx`: 65536 → 2; 32768 or less → 1, i.e. plain RoPE. The derivation is required, not cosmetic: llama.cpp treats 32768 × factor as the training length and caps any bigger slot.

Needle-in-a-haystack test: 59.7k tokens of this repo's source, with facts planted at tokens 9.3k / 42.6k / 58.6k. It scored **3/3** with both the shipped and the final flags.

Program.cs sent whole (26k tokens) scored 3/3 on start/end questions with the shipped flags. With the final flags it scored 2/3: it named the second route as the first. That is one greedy sample, weighed against the perplexity results above.

### Speed at depth is the real ceiling

| Final config | |
|---|---|
| Short prompt (`bench.py`) | 27.8 tok/s decode, 446 tok/s prefill — unchanged |
| 26k-token prompt from scratch | 3.6 min prefill, then 13 tok/s decode |
| 59.7k-token prompt from scratch | **17 min** prefill, then 8 tok/s decode |
| New tokens near a full 64k context | ~30 tok/s |

Cached turns only pay for their new tokens. An OpenCode compaction near the ceiling is different: it re-reads everything under a different system prompt, so budget ~15 min for one.

### OpenCode's compaction loop was a config bug

OpenCode 1.18.29 (verified in its bundled `app.asar`) auto-compacts once a turn's tokens reach `limit.context − min(limit.output, 32000)`.

- **Before:** `opencode.jsonc` had `context: 32768, output: 32768`, which left **768 usable tokens**. The system prompt and tools alone are ~9.5k, so every turn compacted. The 9/12 23:24 session compacted 8 times in ~2 minutes, while llama-server never truncated anything.
- **Now:** `context: 65536, output: 8192`, which leaves 57,344 usable. The stale "gpt-oss-20b (local)" label is also fixed.

### Why A4 still failed: Qwen2.5-Coder doesn't make real tool calls

Even with those fixes, A4 went nowhere. Each reply was the tool call written as plain text: a `` ```json `` block around `{"name": "read", "arguments": {…}}`, ending with `finish_reason: stop`. So OpenCode never ran a tool.

Qwen's own chat template asks for `<tool_call>…</tool_call>` tags. This model ignores them, and llama.cpp only parses calls that are inside them. The compaction loop had been hiding this since 9/11:

| OpenCode sessions | Model on 8080 | Tool calls made |
|---|---|---|
| 9/8–9/9 (7 sessions) | gpt-oss-20b | 19, 153, 150, 10, 4, 27, 33 |
| 9/11 onward (8 A4 sessions) | Qwen2.5-Coder-14B (both GGUFs) | **0 in every session** |

Direct test: the same request with 3 tools, via `scripts\toolcall_test.py`. Each model got 5 samples, including one at temperature 0 and one with `parallel_tool_calls`.

| Model | Structured tool calls | Notes |
|---|---|---|
| Qwen2.5-Coder-14B (either GGUF) | **0/5** | fenced JSON as text |
| Qwen2.5-Coder-14B + `--chat-template chatml` | 0/5 | tools not rendered at all: it narrated, refused, or invented file contents |
| gpt-oss-20b | **5/5** | |
| Qwen3-Coder-30B-A3B UD-Q3_K_XL | **5/5** | 4 of 5 batched both reads in parallel |

There is no llama-server option to parse fenced JSON as tool calls. The only way to keep Qwen2.5-Coder in OpenCode would be a proxy that rewrites its replies. That fixes the parsing, but not the underlying problem: a model that wasn't trained hard on tool use.

Qwen3-Coder-30B-A3B's trade-off is context:
- It has 12.85 GiB of weights and uses 14.1 GB of VRAM at 16k context, plus ~51 MiB per extra 1k tokens (q8_0).
- That puts it at roughly **32k at full GPU** (not measured past 16k). It's not enough for Program.cs-sized reads without spilling experts to the CPU.
- `bench.py`: 47.0 tok/s decode, 240.9 tok/s prefill.

### Also changed

- `start-all.cmd` now starts only the chat server: `serve-oss.ps1`, per the decision below. It used to start gpt-oss-20b + FIM + embeddings; Continue, the only client of the last two, hadn't been used since 9/6. Both chat scripts register as `local-coder`, so the launcher decides what OpenCode gets.
- `start-all.ps1`: same list, plus `-ExecutionPolicy Bypass`, because its child shell couldn't run scripts under the Restricted policy.
- `serve-oss.ps1`: added `--parallel 1`, and the default `-Ctx` went from 131072 to 65536.
- `serve.ps1`: its header now says it isn't OpenCode's model.
- `scripts\toolcall_test.py`: the tool-call check. Run it after any model swap.
- Correction to the `--parallel` note: unset, b10819 uses 4 slots sharing one unified pool, and each can reach the full `-Ctx`. Only an explicit `--parallel 4` (as LM Studio passes) splits it into quarters.

### Decision: gpt-oss-20b for OpenCode

OpenCode's `local-coder` is gpt-oss-20b again, via `serve-oss.ps1` at 65536 context. It's the only option here with both working tool calls and long context, and it's the fastest. Qwen2.5-Coder-14B-128K stays available through `serve.ps1` for work that doesn't need tool calls, such as aider and chat.

| Check (final config) | Result |
|---|---|
| `/props` | `total_slots 1`, `n_ctx 65536` |
| `toolcall_test.py 3 2000` | **5/5** structured tool calls |
| `bench.py` | 56.7 tok/s decode, 892 tok/s prefill (Qwen2.5-Coder-14B: 27.8 / 446) |
| VRAM | 12.1 GB committed on the Arc, leaving ≥3.4 GB free — enough for the FIM + embeddings servers if Continue comes back |

`opencode.jsonc` now has `context 65536` and `output 16384`, so compaction triggers at 49,152 tokens.

- **Why output 16384:** gpt-oss's reasoning shares the output budget. Across 411 steps of the 9/8–9/9 sessions, the median reply was 92 tokens, but one step (almost certainly a whole-file write) needed 11,563. At 8192 it would have been truncated into a broken tool call.
- **Why 65536, not the native 131072:** the full window fits in VRAM, even with the FIM and embeddings servers (§11). The limit is prefill at depth: 437 tok/s at depth 0, 40 tok/s at 65k. Extrapolating from those, an OpenCode compaction takes ~9 min at 49k versus ~45 min near 128k. For deliberate deep work, run `serve-oss.ps1 -Ctx 131072` and change `opencode.jsonc` to match.
