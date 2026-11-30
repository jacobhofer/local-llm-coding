# Launch the local LLM server (llama.cpp Vulkan, build b10819).
#
# Benchmarked ~2.6x faster prompt processing than LM Studio's bundled engine
# on this machine (Arc A770 16GB). See SETUP-PLAN.md for the numbers.
#
# Not OpenCode's model any more (2026-09-13): Qwen2.5-Coder writes tool calls
# as plain text, so OpenCode never runs them (SETUP-PLAN.md section 17). Use it
# for tool-free work (aider, chat); start-all.cmd launches serve-oss.ps1.
#
#   .\serve.ps1                       # default model
#   .\serve.ps1 -Model "K:\LLM\models\...\other.gguf" -Ctx 16384

param(
    [string]$Model = "K:\LLM\models\unsloth\Qwen2.5-Coder-14B-Instruct-128K-GGUF\Qwen2.5-Coder-14B-Instruct-Q4_K_M.gguf",
    [int]$Ctx      = 65536,
    [int]$Port     = 8080,
    [string]$Alias = "local-coder"
)

$exe = "K:\LLM\llama.cpp\vulkan\llama-server.exe"

if (-not (Test-Path $exe))   { Write-Error "Missing $exe"; exit 1 }
if (-not (Test-Path $Model)) { Write-Error "Missing model: $Model"; exit 1 }

# YaRN factor sized to the window actually served - see the 2026-09-13 notes.
$RopeScale = [math]::Max(1, $Ctx / 32768)

Write-Host "Model:    $(Split-Path $Model -Leaf)"
Write-Host "Context:  $Ctx (YaRN x$RopeScale)"
Write-Host "Endpoint: http://127.0.0.1:$Port/v1"
Write-Host ""

# --threads 6: the i5-9600K has 6 real cores and no hyperthreading;
#              oversubscribing hurts on this CPU.
# --flash-attn: meaningfully smaller KV cache, keep it on.
# --cache-type-k/v q8_0: quantizes the KV cache. Measured on this box at 32k
#              context: 13,507 MB -> 11,586 MB, a 1.9 GB saving, with NO
#              measurable cost (26.9 vs 26.8 tok/s generation, 387 vs 378
#              prefill). Going further to q4_0 saves more but degrades
#              long-context recall noticeably - q8_0 is the sweet spot.
# --jinja: renders the model's own chat template instead of llama.cpp's
#   built-in fallback. Needed for reliable OpenAI-style structured tool_calls -
#   agentic clients like OpenCode can otherwise get tool calls back as
#   plain-text JSON instead of a parsed tool_calls field.
# --parallel 1: left unset, this build (b10819) picks "auto" = 4 slots that
#   share one unified KV pool (serve-8080.log, 2026-09-11: "n_slots = 4,
#   n_ctx_slot = 32768, kv_unified = 'true'") - any one slot can reach the
#   full -Ctx, but concurrent requests compete for the same cells. An
#   explicit --parallel 4 (what LM Studio passes) turns the unified pool off
#   and really does cut each slot to -Ctx/4 (32768 -> 8192). OpenCode only
#   ever drives one conversation against this endpoint at a time, so
#   pinning to 1 hands the whole -Ctx budget to the only slot in use, at no
#   extra VRAM cost (the KV cache size is set by -Ctx, not the slot count).
# --device Vulkan1: pin to the Arc. Vulkan0 is the UHD 630 iGPU (drives the
#   monitor), which reports ~16 GB "free" of borrowed system RAM.
# 2026-09-11: tried $Ctx 65536 with --rope-scaling yarn --yarn-orig-ctx 32768
#   on the lmstudio-community GGUF. The server logged "the slot context
#   (65536) exceeds the training context of the model (32768) - capping" and
#   silently fell back to 32768: that file has qwen2.context_length = 32768
#   and no rope.scaling keys, and the server's cap keys off context_length
#   alone, so no rope flag can lift it.
# 2026-09-13: switched to Unsloth's 128K GGUF (same model, same Q4_K_M).
#   Its metadata has context_length = 131072 plus rope.scaling.type = yarn,
#   factor = 4, original_context_length = 32768, so the server no longer
#   caps the slot: the log shows n_ctx_train = 131072, n_ctx_slot = 65536
#   and no "capping" line. --rope-scaling / --yarn-orig-ctx restate that
#   metadata (redundant with this file, harmless).
#   --rope-scale $RopeScale: the file's factor 4 is sized for 131072, and
#     static YaRN taxes every prompt, short ones included. Qwen's advice is
#     to size the factor to the window you actually use, so it's derived
#     from -Ctx above (65536 -> 2; 32768 or less -> 1, i.e. plain RoPE).
#     llama.cpp then takes 32768 x factor as the training length ("custom
#     YaRN scaling detected ... n_ctx_train adjusted to 65536") and would
#     cap any bigger slot - deriving the factor from -Ctx keeps them in step.
#   --override-kv ...attn_factor=float:1.0: the file also bakes in
#     rope.scaling.attn_factor = 1.1386 (YaRN's attention-magnitude term,
#     0.1*ln(4)+1). This build applies that key as a raw multiplier AND
#     adds YaRN's own term, so as shipped attention is scaled twice.
#     llama-perplexity, 8 x 4k chunks of Fabula Ultima C#, same KV/FA:
#       old non-YaRN file                          3.302
#       new file, plain RoPE, attn_factor 1.0      3.303   same weights
#       old file + injected attn_factor 1.1386     3.356   key alone: +1.6%
#       new file as shipped (x4 + baked key)       3.521   double-scaled: +6.6%
#       new file, x4, attn_factor 1.0              3.357   +1.7%
#       new file, x2, attn_factor 1.0  <- this     3.315   +0.4%
#     (the x2-vs-x4 and shipped-vs-fixed gaps held on 8/8 chunks)
#   Why 65536 and not 128K - VRAM, measured at 65536 (49/49 layers on GPU):
#     weights 8148 MiB + KV 6528 MiB (q8_0, ~102 MiB per 1k tokens)
#     + compute 165 MiB = 14841 MiB of 15488 MiB free -> ~650 MiB spare,
#     nothing spilled to shared memory. 131072 needs 13 GiB of KV on top of
#     the weights: with --n-gpu-layers auto it does start (32/49 layers on
#     GPU, ~7.5 GiB of weights+KV in system RAM, 19 GB host RAM used) but
#     decodes at 7.5 tok/s even on short prompts (vs 27.8) - not usable.
#   Expected, harmless startup warning: "common_fit_params: failed to fit
#     params to free device memory: n_gpu_layers already set by user to
#     999, abort". --fit wants a 1024 MiB margin and we leave ~650; "abort"
#     means the auto-fit step gives up adjusting, not that the server
#     stops - it loads fully and runs.
#   Verified with these exact flags: a 59.7k-token needle test (facts
#     planted at tokens 9.3k / 42.6k / 58.6k) returned all three; at 32k
#     context perplexity is 2.544 vs 2.551 for the old native file (shipped
#     settings: 2.689). Program.cs sent whole (26k tokens) got 2 of 3
#     start/end questions (named the 2nd route as the 1st); the shipped
#     settings got 3/3 on that one greedy sample but lose on every
#     perplexity measure above.
#   Speed: short prompts unchanged (scripts\bench.py: 27.8 tok/s decode,
#     446 tok/s prefill), but prefill slows as the context fills. From
#     scratch, 26k tokens took 3.6 min (13 tok/s decode after) and 59.7k
#     took 17 min (8 tok/s decode after). Cached turns only pay for their
#     new tokens - ~30 tok/s once the context is nearly full.
#   VRAM is now full: the FIM (8081, ~1.5 GB) and embeddings (8082,
#     ~0.3 GB) servers from start-all.ps1 will not fit next to this. Each
#     1k of -Ctx you drop frees ~102 MiB if you need them running together.
#   Old behaviour: -Model <lmstudio-community path> -Ctx 32768.
& $exe `
    --model $Model `
    --device Vulkan1 `
    --n-gpu-layers 999 `
    --ctx-size $Ctx `
    --rope-scaling yarn `
    --yarn-orig-ctx 32768 `
    --rope-scale $RopeScale `
    --override-kv qwen2.rope.scaling.attn_factor=float:1.0 `
    --flash-attn on `
    --cache-type-k q8_0 `
    --cache-type-v q8_0 `
    --parallel 1 `
    --jinja `
    --threads 6 `
    --host 127.0.0.1 `
    --port $Port `
    --alias $Alias
