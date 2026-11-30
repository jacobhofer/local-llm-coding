# Launch gpt-oss-20b as the primary chat model on port 8080.
#
# Benchmarked on this box (llama-bench, Vulkan b10819):
#   prefill 1013.7 tok/s   generation 62.1 tok/s
# versus Qwen2.5-Coder-14B Q4 at 528.6 / 27.3 - roughly 2x on both axes,
# from a larger model. MoE: 20.9B total, ~3.6B active per token.
#
# Models stay on K: deliberately. The C: SSD (Samsung 840, 2012 SATA) reads at
# 184 MB/s vs the K: IronWolf HDD at 212 MB/s - the "SSD" is the slower drive.

param(
    [string]$Model = "K:\LLM\models\ggml-org\gpt-oss-20b-GGUF\gpt-oss-20b-MXFP4.gguf",
    # 65536 since 2026-09-13, to match opencode.jsonc's local-coder limit.
    # The full native 131072 fits too - even with the FIM and embeddings
    # servers loaded - because gpt-oss uses sliding-window attention on
    # alternating layers, so its KV cache costs ~12 KB/token where Devstral-24B
    # costs 80 KB/token. The limit is time, not memory: prefill collapses with
    # depth (measured 437 tok/s at depth 0, 40 tok/s at 65k), and an OpenCode
    # compaction re-reads the whole conversation from scratch - roughly 9 min
    # at 49k (the most OpenCode lets a turn reach with this config) versus
    # ~45 min near 128k, extrapolated from those two measurements. For
    # deliberate deep work, run -Ctx 131072 and raise opencode.jsonc to match.
    [int]$Ctx      = 65536,
    [int]$Port     = 8080,
    [string]$Alias = "local-coder",
    # gpt-oss was trained with three effort levels (low/medium/high); llama.cpp
    # defaults to medium. "high" makes it spend visibly more tokens in the
    # analysis channel before answering - slower and pricier in context budget,
    # but a real quality lever, not just a prompting trick. Set here rather than
    # via OpenCode's per-model reasoningEffort option because that option is
    # currently dropped for @ai-sdk/openai-compatible providers (opencode#27361).
    #
    # Measured cost of "high" via mitmproxy capture on 2026-09-13 (simple
    # "list files, read one, summarize" task, 4 turns): completion tokens were
    # 7704, 8500, 468, 461 - the first two turns alone were 17,704 of 18,933
    # total completion tokens (94%), all reasoning before the model reached a
    # real answer. That reasoning burn is a bigger driver of turn latency and
    # of how fast a session climbs toward opencode.jsonc's 49,152-token
    # compaction ceiling than prompt growth is - cache reuse across turns was
    # fine (68-88% after the cold first turn). If a session is compacting
    # sooner than expected, try "medium" here before assuming context is the
    # problem.
    [string]$ReasoningEffort = "high"
)

$exe = "K:\LLM\llama.cpp\vulkan\llama-server.exe"

if (-not (Test-Path $exe))   { Write-Error "Missing $exe"; exit 1 }
if (-not (Test-Path $Model)) { Write-Error "Missing model: $Model"; exit 1 }

Write-Host "Model:    $(Split-Path $Model -Leaf)"
Write-Host "Context:  $Ctx"
Write-Host "Endpoint: http://127.0.0.1:$Port/v1"
Write-Host ""

# --reasoning-format deepseek: gpt-oss emits chain-of-thought. This routes it to
#   message.reasoning_content instead of message.content, so Continue renders
#   only the answer rather than raw thinking. Without it, CoT lands in the chat.
# --cache-type-k/v q8_0: ~halves KV cache with no measured quality or speed cost.
# --jinja: renders the model's own chat template (harmony format for gpt-oss)
#   instead of llama.cpp's built-in fallback. Needed for OpenAI-style structured
#   tool_calls to come back reliably - without it, agentic clients like OpenCode
#   can get tool calls rendered as plain-text JSON instead of a parsed tool_calls
#   field, which breaks their edit/bash tool loop.
# --device Vulkan1: pin to the Arc. Vulkan0 is the UHD 630 iGPU (drives the
#   monitor), which reports ~16 GB "free" of borrowed system RAM.
# --parallel 1 (added 2026-09-13): left unset, llama-server makes 4 slots that
#   share one KV pool, and OpenCode only drives one conversation at a time -
#   same reasoning as serve.ps1.
# Registers as "local-coder": since 2026-09-13 this is OpenCode's model, and
#   start-all.cmd launches it. serve.ps1 uses the same alias, but its
#   Qwen2.5-Coder writes tool calls as plain text (SETUP-PLAN.md section 17),
#   so don't run it in this one's place while using OpenCode.
& $exe `
    --model $Model `
    --device Vulkan1 `
    --n-gpu-layers 999 `
    --ctx-size $Ctx `
    --flash-attn on `
    --cache-type-k q8_0 `
    --cache-type-v q8_0 `
    --parallel 1 `
    --reasoning-format deepseek `
    --reasoning-effort $ReasoningEffort `
    --jinja `
    --threads 6 `
    --host 127.0.0.1 `
    --port $Port `
    --alias $Alias
