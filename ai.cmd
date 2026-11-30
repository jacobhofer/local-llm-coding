@echo off
REM Launch Aider against the local gpt-oss-20b server.
REM
REM Run this from inside any git repo:
REM     K:\LLM\ai.cmd
REM     K:\LLM\ai.cmd src\game.js src\scoring.js
REM     K:\LLM\ai.cmd --message "add a discard pile to the deck model" src\deck.js
REM
REM Config lives in %USERPROFILE%\.aider.conf.yml
REM Requires the chat server on 8080 (K:\LLM\start-all.cmd).

setlocal

REM litellm reads these; they point Aider at the local server instead of OpenAI.
set OPENAI_API_BASE=http://127.0.0.1:8080/v1
set OPENAI_API_KEY=dummy

REM Fail early with a clear message rather than a confusing litellm timeout.
curl -s -m 3 http://127.0.0.1:8080/v1/models >nul 2>&1
if errorlevel 1 (
    echo.
    echo   ERROR: no server on 127.0.0.1:8080
    echo   Start it first:  K:\LLM\start-all.cmd
    echo.
    exit /b 1
)

"%LOCALAPPDATA%\Programs\Python\Python312\Scripts\aider.exe" %*
endlocal
