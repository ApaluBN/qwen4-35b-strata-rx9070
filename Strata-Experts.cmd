@echo off
setlocal
set "EXPERT_VIEW=%~f0"
powershell.exe -NoProfile -Command "$body = [IO.File]::ReadAllText($env:EXPERT_VIEW,[Text.Encoding]::UTF8); & ([scriptblock]::Create(($body -split '###POWERSHELL###',3)[2]))"
if /i not "%~1"=="--check" pause
exit /b
###POWERSHELL###
$ErrorActionPreference = 'Stop'
$log = Join-Path $env:LOCALAPPDATA 'Strata\install\strata-qwen4-35b-a3b-gsq-rco-q4_k_s-abliterated.log'
if (!(Test-Path -LiteralPath $log)) { Write-Host '找不到 Qwen4-35B 启动日志，请先从 Strata 启动一次模型。'; return }
function Show-Experts([string]$path) {
    $entries = (Get-Content -LiteralPath $path -Raw -Encoding UTF8) -split '(?m)^.*?engine started:'
    $session = $entries[-1]
    $start = [regex]::Match($session,'(?m)^strata start:.*?slots=(\d+)/\d+/(\d+)')
    $budget = [regex]::Match($session,'RAM budget [\d.]+ GiB: (\d+) of ')
    if (!$start.Success) { Write-Host '最新启动尚无完整统计，请等模型加载完再查看。'; return }
    $gpu = [int]$start.Groups[1].Value
    $total = [int]$start.Groups[2].Value
    Write-Host ('显存专家     {0} / {1}' -f $gpu,$total)
    if (!$budget.Success) { Write-Host '本次日志缺少 RAM 补充专家数，无法确认覆盖率。'; return }
    $ram = [int]$budget.Groups[1].Value
    $count = $gpu + $ram
    Write-Host ('内存补充     {0}' -f $ram)
    if ($count -gt $total -or $total -le 0) { Write-Host '日志计数异常，无法确认覆盖率。'; return }
    $color = 'Yellow'
    if ($count -eq $total) { $color = 'Green' }
    Write-Host ('启动覆盖     {0} / {1}  ({2:F2}%)   缺 {3} 个' -f $count,$total,($count*100.0/$total),($total-$count)) -ForegroundColor $color
    $reads = [regex]::Matches($session,'files \d+ blobs ([\d.]+) MB read')
    if ($reads.Count) { Write-Host ('专家文件累计读取  {0} MB' -f $reads[$reads.Count-1].Groups[1].Value) }
    $hits = [regex]::Matches($session,'decode expert cache hit rate: ([\d.]+%)')
    if ($hits.Count) { Write-Host ('最近一次解码的 GPU 专家命中率  {0}' -f $hits[$hits.Count-1].Groups[1].Value) }
}
Write-Host 'Qwen4-35B   Strata 最近一次启动记录' -ForegroundColor Cyan
Write-Host ('日志更新时间  {0:yyyy-MM-dd HH:mm:ss}' -f (Get-Item -LiteralPath $log).LastWriteTime)
if (!(Get-Process -Name strata -ErrorAction SilentlyContinue)) { Write-Host '引擎已退出，以下为历史记录。' -ForegroundColor Yellow }
Show-Experts $log
