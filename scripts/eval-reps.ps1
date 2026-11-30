# Measure PASS RATE, not a single pass/fail.
#
# Why this exists: SETUP-PLAN.md §14 drew a conclusion from one failing run, and
# §15 nearly drew the opposite conclusion from one passing run. Both were wrong -
# a single sample of a stochastic system tells you almost nothing. This runs the
# identical task N times from the identical baseline and reports how often the
# build passes unaided.
#
#   .\eval-reps.ps1 -Label base -Reps 5
#   .\eval-reps.ps1 -Label devstral -Reps 5 -Model openai/devstral

param(
    [Parameter(Mandatory = $true)][string]$Label,
    [int]   $Reps       = 5,
    [string]$Repo       = "K:\Development\fabula-ultima-combat",
    [string]$Baseline   = "a8b1c45",
    [string]$Model      = "openai/local-coder",
    [int]   $MapTokens  = 1024,
    # Run scripts\fix-usings.py on a failed build and re-check. Records BOTH the
    # first-try rate and the post-repair rate, so one pass over N runs measures
    # the model and the pipeline separately.
    [switch]$Repair,
    # Hard cap per run. Observed successful runs finish in ~10 min; anything
    # beyond that is the hang described below, not slow progress.
    [int]$TimeoutMin = 14,
    # aider's edit format. "diff" (default for most models) has the model emit
    # search/replace blocks; "whole" has it rewrite entire files. Weaker models
    # are often more reliable with "whole" because it removes the need to match
    # existing text exactly - worth testing against the ~36% first-try rate.
    [string]$EditFormat = "",
    # Inject CONVENTIONS.md + repo .aider.conf.yml before each run, so the model
    # sees the project's house rules. The baseline commit predates both files.
    [switch]$Conventions
)

$env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' +
            [Environment]::GetEnvironmentVariable('Path','User')
$env:OPENAI_API_BASE = "http://127.0.0.1:8080/v1"
$env:OPENAI_API_KEY  = "dummy"

$task = "Add a SeededRoller class to src/FabulaUltima.Rules/Dice.cs implementing IRoller. It wraps System.Random with an integer seed so tests get reproducible but varied dice without enumerating every value the way SequenceRoller requires. It must never exhaust. Expose the seed as a public read-only property. Match the existing file's XML documentation style. Then add tests/FabulaUltima.Rules.Tests/DiceTests.cs covering: same seed gives the same sequence, different seeds differ, values fall within [1,size], and it does not exhaust over many rolls."

$aider = "$env:LOCALAPPDATA\Programs\Python\Python312\Scripts\aider.exe"
Set-Location $Repo

$results = @()
for ($i = 1; $i -le $Reps; $i++) {
    $branch = "rep-$Label-$i"

    # fix-usings.py edits the working tree and does NOT commit, so the previous
    # run leaves DiceTests.cs modified. Without this reset, `git checkout -b`
    # aborts, the run silently continues on the PREVIOUS run's already-repaired
    # tree, and every subsequent run reports a fast bogus PASS. That happened.
    git reset  --hard -q HEAD 2>$null
    git clean  -fdq            2>$null
    git checkout -q main       2>$null
    git branch -D $branch      2>$null | Out-Null
    git checkout -q -b $branch $Baseline 2>$null

    # The baseline commit predates CONVENTIONS.md, and `git clean -fdq` above
    # would delete it anyway, so inject it fresh each run from a master copy
    # kept outside the repo. Without this, -Conventions silently tests nothing.
    if ($Conventions) {
        Copy-Item "K:\LLM\conventions\fabula-CONVENTIONS.md" `
                  (Join-Path $Repo "CONVENTIONS.md") -Force
        Copy-Item "K:\LLM\conventions\fabula-aider.conf.yml" `
                  (Join-Path $Repo ".aider.conf.yml") -Force
    }

    # Refuse to measure anything unless we are provably at a clean baseline.
    # The injected files are untracked and would otherwise read as "dirty".
    $head  = (git rev-parse --short HEAD 2>$null)
    $dirty = @(git status --porcelain 2>$null |
               Where-Object { $_ -notmatch '\.gitignore|CONVENTIONS\.md|\.aider\.conf\.yml' })
    if ($head -ne $Baseline -or $dirty.Count -gt 0) {
        Write-Host "run $i/$Reps SKIPPED - not at clean baseline (HEAD=$head, dirty=$($dirty.Count))" -ForegroundColor Red
        $results += [pscustomobject]@{
            Run = $i; FirstTry = "INVALID"; Repaired = "-"; Final = "INVALID"
            Tests = "-"; Wrote = "-"; Min = 0
        }
        continue
    }

    Write-Host "run $i/$Reps ..." -NoNewline
    $sw = [Diagnostics.Stopwatch]::StartNew()

    # aider does NOT reliably exit after --message completes: observed hanging
    # 21 minutes on an already-committed change, 0% CPU, no connection to the
    # model server. Without a cap the harness stalls forever; the work is
    # already committed by then, so killing it loses nothing.
    #
    # The cap is a watchdog job rather than Start-Process -ArgumentList, because
    # that mangles arguments containing brackets and quotes - the task string
    # has "[1,size]" in it, and Start-Process silently passed nothing, producing
    # five 0-minute "PASS" runs against an untouched repo. The call operator &
    # passes an array correctly, so invocation stays with & and only the timeout
    # is delegated.
    $watchdog = Start-Job -ArgumentList ($TimeoutMin * 60) -ScriptBlock {
        param($sec)
        Start-Sleep -Seconds $sec
        Get-Process aider -ErrorAction SilentlyContinue |
            Stop-Process -Force -ErrorAction SilentlyContinue
    }
    $fmt = @()
    if ($EditFormat) { $fmt = @("--edit-format", $EditFormat) }
    & $aider --model $Model --map-tokens $MapTokens --no-show-model-warnings `
             @fmt --yes-always --no-analytics --message $task `
             "src/FabulaUltima.Rules/Dice.cs" 2>&1 | Out-Null
    Stop-Job   $watchdog -ErrorAction SilentlyContinue
    Remove-Job $watchdog -Force -ErrorAction SilentlyContinue
    $sw.Stop()

    & dotnet build --nologo -v q 2>&1 | Out-Null
    $firstTry = ($LASTEXITCODE -eq 0)

    # Distinguish "wrote nothing" from "wrote something broken" - very different
    # failures. An untouched repo BUILDS FINE, so without this guard a harness
    # bug that stops aider from running reports a clean 100% pass rate. That
    # happened; the guard is the only reason it was caught.
    $wroteTests = Test-Path "tests/FabulaUltima.Rules.Tests/DiceTests.cs"
    if (-not $wroteTests) { $firstTry = $false }

    $final = $firstTry
    $repaired = "-"
    if (-not $firstTry -and $Repair) {
        $env:PYTHONIOENCODING = "utf-8"
        & python "K:\LLM\scripts\fix-usings.py" 2>&1 | Out-Null
        $final = ($LASTEXITCODE -eq 0)
        $repaired = $(if ($final) { "fixed" } else { "no" })
    }

    # Compiling is not the bar - the suite has to stay green.
    $testsPass = "-"
    if ($final) {
        & dotnet test --nologo -v q 2>&1 | Out-Null
        $testsPass = $(if ($LASTEXITCODE -eq 0) { "green" } else { "RED" })
    }

    $results += [pscustomobject]@{
        Run = $i
        FirstTry = $(if($firstTry){"PASS"}else{"FAIL"})
        Repaired = $repaired
        Final = $(if($final){"PASS"}else{"FAIL"})
        Tests = $testsPass
        Wrote = $(if($wroteTests){"yes"}else{"no"})
        Min = [math]::Round($sw.Elapsed.TotalMinutes,1)
    }
    Write-Host " first=$(if($firstTry){'PASS'}else{'FAIL'}) final=$(if($final){'PASS'}else{'FAIL'}) tests=$testsPass  ($([math]::Round($sw.Elapsed.TotalMinutes,1)) min)"
}

git checkout -q main 2>$null

Write-Host ""
$results | Format-Table -AutoSize
$first = @($results | Where-Object FirstTry -eq "PASS").Count
$final = @($results | Where-Object Final    -eq "PASS").Count
$green = @($results | Where-Object Tests    -eq "green").Count
Write-Host "$Label  first-try : $first/$Reps  ($([math]::Round(100*$first/$Reps))%)  <- the model alone"
Write-Host "$Label  after fix : $final/$Reps  ($([math]::Round(100*$final/$Reps))%)  <- the pipeline" -ForegroundColor Cyan
Write-Host "$Label  suite green: $green/$Reps" -ForegroundColor Cyan
