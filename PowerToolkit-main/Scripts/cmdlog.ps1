<#
.SYNOPSIS
    Display clean, styled terminal command history with durations.
.CATEGORY
    Monitoring
#>

function Show-GuiLog {
    $dir = Join-Path $env:LOCALAPPDATA 'PowerToolkit'
    $log = Join-Path $dir 'gui-activity.enc'
    $passFile = Join-Path $dir 'gui-pass.bin'
    if (-not (Test-Path $log)) { return }
    Add-Type -AssemblyName System.Security
    $key = $null
    if (Test-Path $passFile) { $key = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($passFile), $null, 'CurrentUser') }
    Write-Host "`nRun from the GUI (last 50):" -ForegroundColor Cyan
    $lines = foreach ($l in Get-Content $log) {
        try { [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($l), $key, 'CurrentUser')) } catch { }
    }
    $lines | Where-Object { $_ -match '^\S+ \S+\s+run\s' } | Select-Object -Last 50 | ForEach-Object { Write-Host "  $_" -ForegroundColor Green }
}

$history = Get-History -ErrorAction SilentlyContinue

if (-not $history) {
    $file = Join-Path $env:APPDATA 'Microsoft\Windows\PowerShell\PSReadLine\ConsoleHost_history.txt'
    if (Test-Path $file) {
        Write-Host "Last 50 commands typed in PowerShell windows (no times or durations):" -ForegroundColor Cyan
        Get-Content $file -Tail 50 -Encoding UTF8 | ForEach-Object { Write-Host "  $_" -ForegroundColor Green }
    }
    else { Write-Host "No command history found." -ForegroundColor Yellow }
    Show-GuiLog
    return
}

Clear-Host
Write-Host "==========================================================================================" -ForegroundColor Cyan
Write-Host "                               TERMINAL COMMAND HISTORY                                   " -ForegroundColor Cyan
Write-Host "==========================================================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host ("{0,-5} | {1,-10} | {2,-10} | {3}" -f "ID", "TIME", "DURATION", "COMMAND") -ForegroundColor DarkYellow
Write-Host ("-" * 90) -ForegroundColor DarkGray

foreach ($entry in $history) {
    $time = if ($entry.StartExecutionTime) { $entry.StartExecutionTime.ToString("HH:mm:ss") } else { "--:--:--" }
    $duration = if ($entry.EndExecutionTime -and $entry.StartExecutionTime) {
        "{0:N2}s" -f ($entry.EndExecutionTime - $entry.StartExecutionTime).TotalSeconds
    } else { "0.00s" }

    Write-Host ("{0,-5}" -f "[$($entry.Id)]") -ForegroundColor Cyan -NoNewline
    Write-Host " | " -ForegroundColor DarkGray -NoNewline
    Write-Host ("{0,-10}" -f $time) -ForegroundColor Gray -NoNewline
    Write-Host " | " -ForegroundColor DarkGray -NoNewline
    Write-Host ("{0,-10}" -f $duration) -ForegroundColor DarkCyan -NoNewline
    Write-Host " | " -ForegroundColor DarkGray -NoNewline
    Write-Host $entry.CommandLine -ForegroundColor Green
}

Write-Host ("-" * 90) -ForegroundColor DarkGray
Show-GuiLog
Write-Host "Tip: Type 'h' for quick raw history, or 'cmdlog' for this styled table." -ForegroundColor DarkGray
Write-Host ""
