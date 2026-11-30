# Launch the autocomplete (fill-in-the-middle) server on port 8081.
#
# This is a small BASE model, not an instruct tune - FIM is a base-model
# capability, and instruct tunes are noticeably worse at it. It runs alongside
# the main 14B on port 8080:  1.3 GB + 8.4 GB against 15.88 GB of VRAM.
#
# Start both:
#   Start-Process powershell -ArgumentList '-File K:\LLM\serve.ps1'
#   Start-Process powershell -ArgumentList '-File K:\LLM\serve-fim.ps1'

param(
    [string]$Model = "K:\LLM\models\QuantFactory\Qwen2.5-Coder-1.5B-GGUF\Qwen2.5-Coder-1.5B.Q6_K.gguf",
    [int]$Ctx      = 8192,
    [int]$Port     = 8081,
    # Keep "qwen2.5-coder" in the alias: Continue picks the FIM prompt template
    # from the model name, and the wrong template produces garbage completions.
    [string]$Alias = "qwen2.5-coder-1.5b-fim"
)

$exe = "K:\LLM\llama.cpp\vulkan\llama-server.exe"

if (-not (Test-Path $exe))   { Write-Error "Missing $exe"; exit 1 }
if (-not (Test-Path $Model)) { Write-Error "Missing model: $Model"; exit 1 }

Write-Host "FIM model: $(Split-Path $Model -Leaf)"
Write-Host "Context:   $Ctx"
Write-Host "Endpoint:  http://127.0.0.1:$Port/v1"
Write-Host ""

# Smaller context than the chat server on purpose: autocomplete only ever sees
# a window around the cursor, and a smaller KV cache leaves room for the 14B.
# --device Vulkan1: pin to the Arc. Vulkan0 is the UHD 630 iGPU (drives the
#   monitor), which reports ~16 GB "free" of borrowed system RAM.
& $exe `
    --model $Model `
    --device Vulkan1 `
    --n-gpu-layers 999 `
    --ctx-size $Ctx `
    --flash-attn on `
    --threads 6 `
    --host 127.0.0.1 `
    --port $Port `
    --alias $Alias
