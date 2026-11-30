# Repeatable A/B harness for agentic-coding configs.
#
# Runs the SAME task from the SAME clean baseline under different settings, then
# scores it on the only thing that matters: does `dotnet build` pass first try,
# with no human intervention?
#
# This exists because the first real trial (SETUP-PLAN.md §14) failed on a
# missing `using`, and guessing at fixes is how you end up with a config that
# feels better but isn't.
#
#   .\eval-agent.ps1 -Label "map4096" -MapTokens 4096
#   .\eval-agent.ps1 -Label "whole"   -EditFormat whole
#   .\eval-agent.ps1 -Label "qwen3"   -Model openai/qwen3-coder

param(
    [Parameter(Mandatory = $true)][string]$Label,
    [string]$Repo       = "K:\Development\fabula-ultima-combat",
    [string]$Baseline   = "a8b1c45",
    [string]$Model      = "openai/local-coder",
    [int]   $MapTokens  = 1024,
    [string]$EditFormat = "",
    [string]$Task       = "Add a SeededRoller class to src/FabulaUltima.Rules/Dice.cs implementing IRoller. It wraps System.Random with an integer seed so tests get reproducible but varied dice without enumerating every value the way SequenceRoller requires. It must never exhaust. Expose the seed as a public read-only property. Match the existing file's XML documentation style. Then add tests/FabulaUltima.Rules.Tests/DiceTests.cs covering: same seed gives the same sequence, different seeds differ, values fall within [1,size], and it does not exhaust over many rolls."
)

$env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' +
            [Environment]::GetEnvironmentVariable('Path','User')
$env:OPENAI_API_BASE = "http://127.0.0.1:8080/v1"
$env:OPENAI_API_KEY  = "dummy"

$branch = "eval-$Label"
Set-Location $Repo

# Always start from the same commit, so runs are comparable.
git checkout -q main 2>$null
git branch -D $branch 2>$null | Out-Null
git checkout -q -b $branch $Baseline

Write-Host "=== $Label ===" -ForegroundColor Cyan
Write-Host "  model=$Model  map-tokens=$MapTokens  edit-format=$(if($EditFormat){$EditFormat}else{'default'})"

$aider = "$env:LOCALAPPDATA\Programs\Python\Python312\Scripts\aider.exe"
$args = @(
    "--model", $Model,
    "--map-tokens", $MapTokens,
    "--no-show-model-warnings", "--yes-always", "--no-analytics",
    "--message", $Task,
    "src/FabulaUltima.Rules/Dice.cs"
)
if ($EditFormat) { $args = @("--edit-format", $EditFormat) + $args }

$sw = [Diagnostics.Stopwatch]::StartNew()
& $aider @args 2>&1 | Out-Null
$sw.Stop()

# The score: does it build unaided?
$build = & dotnet build --nologo -v q 2>&1
$ok = ($LASTEXITCODE -eq 0)
$errCount = ([regex]::Matches(($build -join "`n"), 'error [A-Z]{2}\d+')).Count

Write-Host ""
Write-Host "  BUILD    : $(if($ok){'PASS'}else{"FAIL ($errCount errors)"})" -ForegroundColor $(if($ok){'Green'}else{'Red'})
Write-Host "  duration : $([math]::Round($sw.Elapsed.TotalMinutes,1)) min"
if (-not $ok) {
    ($build | Select-String -Pattern 'error [A-Z]{2}\d+' | Select-Object -First 3) |
        ForEach-Object { Write-Host "    $_" -ForegroundColor DarkRed }
}
Write-Host "  branch   : $branch"
