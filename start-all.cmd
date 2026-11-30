@echo off
REM Launch the local LLM chat server (8080) that OpenCode talks to.
REM
REM This .cmd wrapper exists because PowerShell's execution policy on this
REM machine is Restricted (the Windows 10 client default), which blocks .ps1
REM files from running directly. Batch files are not subject to that policy,
REM so this invokes PowerShell with -ExecutionPolicy Bypass per-process.
REM That changes nothing system-wide - your security settings stay as they are.
REM
REM   8080 - gpt-oss-20b via serve-oss.ps1 (OpenCode's "local-coder", 65536)
REM
REM 2026-09-13: briefly started serve.ps1 (Qwen2.5-Coder-14B 128K) instead, but
REM that model writes tool calls as plain text, so OpenCode never ran them
REM (SETUP-PLAN.md section 17). Both chat scripts register as "local-coder", so
REM whichever starts here is what OpenCode gets - keep opencode.jsonc's
REM local-coder name and limits in step with it.
REM The FIM (8081) and embeddings (8082) servers are no longer started: Continue,
REM their only client, hasn't been used since 2026-09-06. They still fit next to
REM gpt-oss, so start them by hand if you need them:
REM   start "LLM fim 8081"   powershell -NoExit -NoProfile -ExecutionPolicy Bypass -File "K:\LLM\serve-fim.ps1"
REM   start "LLM embed 8082" powershell -NoExit -NoProfile -ExecutionPolicy Bypass -File "K:\LLM\serve-embed.ps1"

setlocal
set HERE=%~dp0

echo Starting chat server (8080) - gpt-oss-20b...
start "LLM chat 8080" powershell -NoExit -NoProfile -ExecutionPolicy Bypass -File "%HERE%serve-oss.ps1"

echo.
echo Launched in a separate window. The model loads in ~15-60s (slower cold off the HDD).
echo Check readiness:  curl http://127.0.0.1:8080/props
endlocal
