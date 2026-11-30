"""
How much context fits for each local model, given 15.88 GiB of VRAM.

Reads architecture straight from each GGUF header rather than trusting docs.
KV cache is allocated up front by llama.cpp, so this is a hard ceiling, not a
soft one - exceed it and the model either fails to load or spills to system RAM
at ~38 GB/s (measured 5x slowdown for a 17% spill; see SETUP-PLAN.md).
"""

import struct
import os
import glob

VRAM_GIB = 15.88
DESKTOP_GIB = 0.70          # measured: dwm, explorer, csrss, etc.
SIDECARS_GIB = 1.72         # FIM server (1.49) + embeddings (0.24)


def gguf_meta(path, want):
    with open(path, "rb") as f:
        f.read(4)
        struct.unpack("<I", f.read(4))
        struct.unpack("<Q", f.read(8))
        n_kv, = struct.unpack("<Q", f.read(8))

        def rd_str():
            n, = struct.unpack("<Q", f.read(8))
            return f.read(n).decode("utf-8", "replace")

        def rd_val(t):
            simple = {0: ("<B", 1), 1: ("<b", 1), 2: ("<H", 2), 3: ("<h", 2),
                      4: ("<I", 4), 5: ("<i", 4), 6: ("<f", 4), 7: ("<?", 1),
                      10: ("<Q", 8), 11: ("<q", 8), 12: ("<d", 8)}
            if t in simple:
                fmt, n = simple[t]
                return struct.unpack(fmt, f.read(n))[0]
            if t == 8:
                return rd_str()
            if t == 9:
                et, = struct.unpack("<I", f.read(4))
                ln, = struct.unpack("<Q", f.read(8))
                return [rd_val(et) for _ in range(ln)]
            raise ValueError(t)

        out = {}
        for _ in range(n_kv):
            k = rd_str()
            t, = struct.unpack("<I", f.read(4))
            v = rd_val(t)
            if any(w in k for w in want):
                out[k] = v
        return out


def pick(m, needle, default=None):
    for k, v in m.items():
        if needle in k:
            return v[0] if isinstance(v, list) and v else v
    return default


def analyse(path):
    m = gguf_meta(path, ["block_count", "head_count", "key_length",
                         "value_length", "context_length", "sliding",
                         "embedding_length"])
    layers = pick(m, "block_count")
    kv_heads = pick(m, "head_count_kv")
    kdim = pick(m, "key_length")
    native = pick(m, "context_length")
    swa = pick(m, "sliding")

    # Qwen and several other architectures omit key_length/value_length and
    # expect head_dim = embedding_length / head_count. Derive it rather than
    # skipping the model, which is what an earlier version of this did.
    if not kdim:
        emb = pick(m, "embedding_length")
        heads = None
        for k, v in m.items():
            if k.endswith("attention.head_count"):
                heads = v[0] if isinstance(v, list) and v else v
        if emb and heads:
            kdim = emb // heads
    vdim = pick(m, "value_length", kdim)

    # Models without GQA report no head_count_kv: every head carries its own KV.
    if not kv_heads:
        for k, v in m.items():
            if k.endswith("attention.head_count"):
                kv_heads = v[0] if isinstance(v, list) and v else v

    if not all([layers, kv_heads, kdim]):
        return None

    # 1 byte/element at q8_0. Sliding-window layers cap their cache at the
    # window, so on a model that alternates them only about half the layers
    # grow with context - that is why gpt-oss is so much cheaper here.
    eff_layers = layers / 2 if swa else layers
    per_tok = eff_layers * kv_heads * (kdim + vdim)

    weights = os.path.getsize(path) / 1024**3
    return dict(layers=layers, kv_heads=kv_heads, kdim=kdim, native=native,
                swa=swa, per_tok=per_tok, weights=weights)


def max_ctx(budget_gib, weights_gib, per_tok):
    free = (budget_gib - weights_gib) * 1024**3
    return max(0, int(free / per_tok))


def fmt_k(n):
    if n <= 0:
        return "no fit"
    return f"{n/1024:,.0f}k"


models = sorted(glob.glob(r"K:\LLM\models\**\*.gguf", recursive=True))
alone = VRAM_GIB - DESKTOP_GIB
shared = alone - SIDECARS_GIB

print(f"\nVRAM {VRAM_GIB} GiB  -  desktop {DESKTOP_GIB}  =  {alone:.2f} GiB for models")
print(f"With FIM + embeddings also loaded: {shared:.2f} GiB for the chat model\n")
print(f"{'model':<34}{'weights':>9}{'KV/tok':>9}{'alone':>12}{'+sidecars':>12}{'native':>9}")
print("-" * 85)

for p in models:
    a = analyse(p)
    if not a:
        continue
    name = os.path.basename(p).replace(".gguf", "")[:33]
    c1 = min(max_ctx(alone, a["weights"], a["per_tok"]), a["native"] or 10**9)
    c2 = min(max_ctx(shared, a["weights"], a["per_tok"]), a["native"] or 10**9)
    print(f"{name:<34}{a['weights']:>8.2f}G{a['per_tok']/1024:>8.0f}K"
          f"{fmt_k(c1):>12}{fmt_k(c2):>14}{fmt_k(a['native'] or 0):>9}")

print("\nNotes:")
print("  * q8_0 KV cache. f16 would double every KV figure.")
print("  * 'native' is the trained context - going past it degrades quality")
print("    regardless of whether the memory fits.")
print("  * Sliding-window models (gpt-oss) cap most layers' cache at the window,")
print("    so their real usage runs below even these numbers.")
