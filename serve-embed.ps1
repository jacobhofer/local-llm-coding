# Launch the embeddings server on port 8082.
#
# Powers Continue's "codebase" context provider (retrieval over your project).
# Tiny model - ~0.3 GB VRAM - so it fits alongside the 14B and the 1.5B.
#
# F16 rather than the Q4_K_M copy LM Studio bundles: embeddings are dense
# vectors compared by cosine similarity, so quantization noise degrades
# retrieval quality more visibly than it degrades text generation. At 262 MB
# the higher precision is essentially free here.

param(
    [string]$Model = "K:\LLM\models\nomic-ai\nomic-embed-text-v1.5-GGUF\nomic-embed-text-v1.5.f16.gguf",
    # 2048, not 8192: this GGUF reports n_ctx_train = 2048, and llama.cpp caps
    # the slot context to that regardless of what we ask for. Requesting 8192
    # just produced a "training context overflow" warning and got capped anyway.
    # Fine for retrieval - Continue chunks code well below this.
    [int]$Ctx      = 2048,
    [int]$Port     = 8082,
    [string]$Alias = "nomic-embed-text"
)

$exe = "K:\LLM\llama.cpp\vulkan\llama-server.exe"

if (-not (Test-Path $exe))   { Write-Error "Missing $exe"; exit 1 }
if (-not (Test-Path $Model)) { Write-Error "Missing model: $Model"; exit 1 }

Write-Host "Embedding model: $(Split-Path $Model -Leaf)"
Write-Host "Endpoint:        http://127.0.0.1:$Port/v1"
Write-Host ""

# --embedding puts the server in embedding-only mode (no text generation).
# --pooling mean is what nomic-embed-text-v1.5 was trained with; the wrong
#   pooling silently produces poor-quality vectors rather than an error.
# --device Vulkan1: pin to the Arc. Vulkan0 is the UHD 630 iGPU (drives the
#   monitor), which reports ~16 GB "free" of borrowed system RAM.
& $exe `
    --model $Model `
    --device Vulkan1 `
    --embedding `
    --pooling mean `
    --n-gpu-layers 999 `
    --ctx-size $Ctx `
    --threads 6 `
    --host 127.0.0.1 `
    --port $Port `
    --alias $Alias
