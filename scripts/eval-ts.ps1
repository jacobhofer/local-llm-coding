# TypeScript arm of the agentic-coding eval.
#
# Mirrors eval-reps.ps1 (the C# harness) so the two are comparable: identical
# task shape, identical baseline discipline, identical guards. What differs is
# the verification - tsc + jest instead of dotnet build + dotnet test.
#
# The C# result was 79% first-try with edit-format=whole. Nothing about that
# number is known to transfer: fix-usings.py is C#-specific, and TypeScript
# raises TS2304/TS2307 rather than CS0103/CS0246. Hence measuring rather than
# assuming.
#
#   .\eval-ts.ps1 -Label ts -Reps 15
#
# NOTE: node_modules is gitignored, so `git clean -fdq` leaves it alone and
# runs do not pay a reinstall. Verified before writing this.

param(
    [Parameter(Mandatory = $true)][string]$Label,
    [int]   $Reps       = 15,
    [string]$Repo       = "K:\Development\salt-and-lamp",
    [string]$Baseline   = "4348092",
    [string]$Model      = "openai/local-coder",
    [int]   $MapTokens  = 1024,
    [string]$EditFormat = "whole",
    [int]   $TimeoutMin = 14
)

$env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' +
            [Environment]::GetEnvironmentVariable('Path','User')
$env:OPENAI_API_BASE = "http://127.0.0.1:8080/v1"
$env:OPENAI_API_KEY  = "dummy"

# Deliberately parallel to the C# task: a small deterministic RNG plus tests.
# It forces an import of Action from ./types, so a cross-module import mistake
# is possible - that being the failure mode the C# arm exhibited.
$task = "Add src/game/rng.ts exporting a SeededRng class: a deterministic pseudo-random generator constructed with a numeric seed, with next() returning a float in [0,1), int(min,max) returning an integer in that inclusive range, and pick<T>(items: readonly T[]) returning one element. Expose the seed as a readonly property. Also export rollAction(rng: SeededRng): Action that picks uniformly from the five Action values, importing Action from './types'. Then add src/game/rng.test.ts covering: the same seed produces the same sequence, different seeds diverge, int() stays within range over many draws, pick() always returns an element of the input, and rollAction() always returns a valid Action. Match the existing test style in src/game/building.test.ts."

$aider = "$env:LOCALAPPDATA\Programs\Python\Python312\Scripts\aider.exe"
Set-Location $Repo

$results = @()
for ($i = 1; $i -le $Reps; $i++) {
    $branch = "rep-$Label-$i"

    git reset  --hard -q HEAD 2>$null
    git clean  -fdq            2>$null      # -x omitted on purpose: keeps node_modules
    git checkout -q main       2>$null
    git branch -D $branch      2>$null | Out-Null
    git checkout -q -b $branch $Baseline 2>$null

    $head  = (git rev-parse --short HEAD 2>$null)
    $dirty = @(git status --porcelain 2>$null)
    if ($head -ne $Baseline -or $dirty.Count -gt 0) {
        Write-Host "run $i/$Reps SKIPPED - not at clean baseline (HEAD=$head, dirty=$($dirty.Count))" -ForegroundColor Red
        $results += [pscustomobject]@{
            Run = $i; FirstTry = "INVALID"; Types = "-"; Tests = "-"; Wrote = "-"; Min = 0 }
        continue
    }

    Write-Host "run $i/$Reps ..." -NoNewline
    $sw = [Diagnostics.Stopwatch]::StartNew()

    # aider can hang after --message completes; kill it rather than stall.
    $watchdog = Start-Job -ArgumentList ($TimeoutMin * 60) -ScriptBlock {
        param($sec)
        Start-Sleep -Seconds $sec
        Get-Process aider -ErrorAction SilentlyContinue |
            Stop-Process -Force -ErrorAction SilentlyContinue
    }
    & $aider --model $Model --map-tokens $MapTokens --edit-format $EditFormat `
             --no-show-model-warnings --yes-always --no-analytics --message $task `
             "src/game/types.ts" 2>&1 | Out-Null
    Stop-Job   $watchdog -ErrorAction SilentlyContinue
    Remove-Job $watchdog -Force -ErrorAction SilentlyContinue
    $sw.Stop()

    # An untouched repo typechecks and passes, so "wrote nothing" must score as
    # a failure or a broken harness reports 100%. This bit the C# arm.
    $wrote = (Test-Path "src/game/rng.ts") -and (Test-Path "src/game/rng.test.ts")

    & npx tsc --noEmit 2>&1 | Out-Null
    $typesOk = ($LASTEXITCODE -eq 0) -and $wrote

    $testsOk = $false
    if ($typesOk) {
        & npm test 2>&1 | Out-Null
        $testsOk = ($LASTEXITCODE -eq 0)
    }

    $results += [pscustomobject]@{
        Run = $i
        FirstTry = $(if($typesOk){"PASS"}else{"FAIL"})
        Types = $(if($typesOk){"ok"}else{"FAIL"})
        Tests = $(if($typesOk){ if($testsOk){"green"}else{"RED"} }else{"-"})
        Wrote = $(if($wrote){"yes"}else{"no"})
        Min = [math]::Round($sw.Elapsed.TotalMinutes,1)
    }
    Write-Host " types=$(if($typesOk){'ok'}else{'FAIL'}) tests=$(if($typesOk){ if($testsOk){'green'}else{'RED'} }else{'-'})  ($([math]::Round($sw.Elapsed.TotalMinutes,1)) min)"
}

git checkout -q main 2>$null

Write-Host ""
$results | Format-Table -AutoSize
$first = @($results | Where-Object FirstTry -eq "PASS").Count
$green = @($results | Where-Object Tests    -eq "green").Count
Write-Host "$Label  typechecks : $first/$Reps  ($([math]::Round(100*$first/$Reps))%)" -ForegroundColor Cyan
Write-Host "$Label  tests green: $green/$Reps  ($([math]::Round(100*$green/$Reps))%)" -ForegroundColor Cyan
