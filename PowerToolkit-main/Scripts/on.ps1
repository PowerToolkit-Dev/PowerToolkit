<#
.SYNOPSIS
    Turn system features on (e.g. 'on sudo').
.CATEGORY
    App Control
.REQUIRESADMIN
    True
#>
param(
    [Parameter(Position = 0)][string]$Target = "sudo",
    [Parameter(Position = 1)][ValidateSet('forceNewWindow', 'disableInput', 'normal')][string]$Mode = 'normal'
)

if ($Target -eq "sudo") {
    Write-Host "Enabling Windows Sudo ($Mode mode)..." -ForegroundColor Cyan
    try {
        Start-Process powershell -Verb RunAs -Wait -ErrorAction Stop -ArgumentList '-NoProfile', '-Command', "sudo config --enable $Mode"
    }
    catch {
        Write-Host "Cancelled or blocked: $($_.Exception.Message)" -ForegroundColor Red
        return
    }
    Write-Host "Windows reports:" -ForegroundColor Green
    sudo config
} else {
    Write-Host "Unknown target: '$Target'. Example: on sudo" -ForegroundColor Yellow
}
