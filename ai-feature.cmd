@echo off
REM One-shot feature build with deterministic repair.
REM
REM   K:\LLM\ai-feature.cmd "add a discard pile to the deck model" src\deck.cs
REM
REM Pipeline:
REM   1. aider writes the change and commits it
REM   2. fix-usings.py builds, and if the failure is a missing `using`, derives
REM      the right namespace by grepping the repo and inserts it
REM   3. rebuild to confirm
REM
REM Why step 2 is a script and not another LLM call: gpt-oss-20b writes correct
REM code ~100% of the time here but omits one `using` on ~80% of runs. Asking it
REM to fix that produced three commits and a hallucinated namespace. Asking a
REM grep produced the right answer 3 times out of 3. Measured, see SETUP-PLAN.md.
REM
REM Use ai.cmd instead for interactive sessions.

setlocal
if "%~1"=="" (
    echo Usage: ai-feature.cmd "task description" [files...]
    exit /b 1
)

set OPENAI_API_BASE=http://127.0.0.1:8080/v1
set OPENAI_API_KEY=dummy
set PYTHONIOENCODING=utf-8

curl -s -m 3 http://127.0.0.1:8080/v1/models >nul 2>&1
if errorlevel 1 (
    echo.
    echo   ERROR: no server on 127.0.0.1:8080  -  run K:\LLM\start-all.cmd
    exit /b 1
)

set TASK=%~1
shift

REM Collect the remaining args as the file list aider should open.
set FILES=
:collect
if "%~1"=="" goto run
set FILES=%FILES% "%~1"
shift
goto collect

:run
echo.
echo === 1/2  generating ===
"%LOCALAPPDATA%\Programs\Python\Python312\Scripts\aider.exe" ^
    --no-show-model-warnings --yes-always --no-analytics ^
    --message "%TASK%" %FILES%

echo.
echo === 2/2  build + repair ===
python "K:\LLM\scripts\fix-usings.py"
set RC=%ERRORLEVEL%

echo.
if "%RC%"=="0" (
    echo   RESULT: build passes.  Review with:  git diff HEAD~1
) else (
    echo   RESULT: build still failing - needs a human.
    echo   Undo with:  git reset --hard HEAD~1
)
exit /b %RC%
endlocal
