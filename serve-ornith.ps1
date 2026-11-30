# Launch Ornith-1.5-9B as a candidate chat model on port 8080, for head-to-head
# comparison against gpt-oss-20b (serve-oss.ps1, the current OpenCode model).
#
# Ornith-1.5-9B: 9B dense, "qwen35" (hybrid-attention) architecture, MIT license,
# native context_length 262144 in the GGUF metadata - so 65536 needs no YaRN
# flags at all, unlike Qwen2.5-Coder-14B's 128K file (see serve.ps1 notes).
# Model card recommends temp=0.6 top_p=0.95 top_k=20 min_p=0.0 presence_penalty=0.0
# for coding/agentic tasks specifically (its "general chat" preset uses
# presence_penalty=1.5, which would fight against repeated tokens like braces
# and variable names - do not use that preset here).

param(
    [string]$Model = "K:\LLM\models\ornith-ai\Ornith-1.5-9B-GGUF\Ornith-1.5-9B-Q6_K.gguf",
    [int]$Ctx      = 65536,
    [int]$Port     = 8080,
    [string]$Alias = "local-coder"
)

$exe = "K:\LLM\llama.cpp\vulkan\llama-server.exe"

if (-not (Test-Path $exe))   { Write-Error "Missing $exe"; exit 1 }
if (-not (Test-Path $Model)) { Write-Error "Missing model: $Model"; exit 1 }

Write-Host "Model:    $(Split-Path $Model -Leaf)"
Write-Host "Context:  $Ctx (native window, no YaRN needed)"
Write-Host "Endpoint: http://127.0.0.1:$Port/v1"
Write-Host ""

# --reasoning-format deepseek: the model emits <think>...</think> before its
#   answer; this routes it to message.reasoning_content instead of message.content,
#   same purpose as in serve-oss.ps1.
# --jinja: required for llama.cpp to parse this model's tool-call format into a
#   structured tool_calls field rather than leaving it as text in the content.
# --device Vulkan1 / --parallel 1 / --cache-type-k/v q8_0 / --threads 6:
#   same reasoning as serve.ps1 and serve-oss.ps1 on this box.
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
    --jinja `
    --temp 0.6 `
    --top-p 0.95 `
    --top-k 20 `
    --min-p 0.0 `
    --presence-penalty 0.0 `
    --threads 6 `
    --host 127.0.0.1 `
    --port $Port `
    --alias $Alias
