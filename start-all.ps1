# Start the local LLM chat server in a separate window, unless it's already up.
#
#   8080 - gpt-oss-20b via serve-oss.ps1 (OpenCode's "local-coder", 65536)
#
# 2026-09-13: briefly serve.ps1 (Qwen2.5-Coder-14B 128K), but that model writes
# tool calls as plain text, so OpenCode can't use it (SETUP-PLAN.md section 17).
# The FIM (8081) and embeddings (8082) servers are no longer started: Continue,
# their only client, hasn't been used since 2026-09-06. They still fit next to
# gpt-oss - add them back to the list below if you need them.
# Execution policy on this machine is Restricted, so this file can't be run
# directly - start-all.cmd does the same job and can.

$here = Split-Path -Parent $MyInvocation.MyCommand.Path

function Test-Port($port) {
    try {
        Invoke-WebRequest "http://127.0.0.1:$port/v1/models" -TimeoutSec 2 -UseBasicParsing | Out-Null
        return $true
    } catch { return $false }
}

foreach ($s in @(
    @{ Port = 8080; Script = "serve-oss.ps1"; Label = "chat (gpt-oss-20b)" }
)) {
    if (Test-Port $s.Port) {
        Write-Host "already running: $($s.Label) on $($s.Port)" -ForegroundColor DarkGray
    } else {
        Write-Host "starting: $($s.Label) on $($s.Port)"
        # -ExecutionPolicy Bypass: without it the child shell refuses to run the
        # script under this machine's Restricted policy.
        Start-Process powershell -ArgumentList "-NoExit", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", (Join-Path $here $s.Script)
    }
}

Write-Host ""
Write-Host "The model loads in ~15-60s (slower when cold off the HDD)."
Write-Host "Check readiness:  curl http://127.0.0.1:8080/props"
