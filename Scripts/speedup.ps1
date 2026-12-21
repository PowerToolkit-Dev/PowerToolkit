<#
.SYNOPSIS
    Make Windows lighter. 'speedup' for the safe set, 'speedup -deep' to also remove telemetry and built-in apps, 'speedup -undo' to reverse.
.CATEGORY
    Maintenance
#>

$deep = $false
$undo = $false
foreach ($a in $args) {
    switch -regex ([string]$a) {
        '^--?deep$' { $deep = $true }
        '^--?undo$' { $undo = $true }
        default {
            Write-Host "Unknown option: $a`nUse: speedup, speedup -deep, or speedup -undo" -ForegroundColor Red
            return
        }
    }
}

$store = Join-Path $env:LOCALAPPDATA 'PowerToolkit\speedup-backup.json'
$saved = @{}
if (Test-Path $store) {
    foreach ($e in @(Get-Content $store -Raw | ConvertFrom-Json)) { $saved["$($e.Kind)|$($e.Path)|$($e.Name)"] = $e }
}
$isAdmin = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

function Save-Backup {
    $null = New-Item -ItemType Directory -Path (Split-Path $store) -Force
    ConvertTo-Json -InputObject @($saved.Values) -Depth 4 | Set-Content -Path $store -Encoding UTF8
}

# ------------------------------------------------------------
# Undo
# ------------------------------------------------------------
if ($undo) {
    if (-not $saved.Count) { Write-Host "Nothing to undo. No backup found." -ForegroundColor Yellow; return }
    foreach ($e in $saved.Values) {
        try {
            if ($e.Kind -eq 'reg') {
                if ($e.Existed) {
                    $v = if ($e.Type -eq 'Binary') { [byte[]]$e.Value } else { $e.Value }
                    if (-not (Test-Path $e.Path)) { New-Item -Path $e.Path -Force | Out-Null }
                    Set-ItemProperty -Path $e.Path -Name $e.Name -Value $v -Type $e.Type -ErrorAction Stop
                }
                else {
                    Remove-ItemProperty -Path $e.Path -Name $e.Name -ErrorAction SilentlyContinue
                }
            }
            elseif ($e.Kind -eq 'task') {
                if ($e.WasEnabled) { Enable-ScheduledTask -TaskPath $e.Path -TaskName $e.Name -ErrorAction Stop | Out-Null }
            }
            else {
                Set-Service -Name $e.Name -StartupType $e.StartType -ErrorAction Stop
                if ($e.StartType -eq 'Automatic' -and $e.WasRunning) { Start-Service -Name $e.Name -ErrorAction SilentlyContinue }
            }
        }
        catch { Write-Host "Could not restore $($e.Name): $($_.Exception.Message) (administrator needed?)" -ForegroundColor Yellow }
    }
    Remove-Item $store -Force -ErrorAction SilentlyContinue
    Write-Host "Restored. Sign out and back in to finish. (Removed apps and deleted temp files are not restored.)" -ForegroundColor Green
    return
}

# ------------------------------------------------------------
# Helpers (every change is saved first, so -undo can reverse it)
# ------------------------------------------------------------
$script:ok = 0
$script:failed = 0

function Set-Reg($path, $name, $value, $type = 'DWord') {
    try {
        if (-not (Test-Path $path)) { New-Item -Path $path -Force -ErrorAction Stop | Out-Null }
        $key = "reg|$path|$name"
        if (-not $saved.ContainsKey($key)) {
            $old = Get-ItemProperty -Path $path -Name $name -ErrorAction SilentlyContinue
            $saved[$key] = [PSCustomObject]@{ Kind = 'reg'; Path = $path; Name = $name; Existed = [bool]$old; Value = $(if ($old) { $old.$name } else { $null }); Type = $type }
        }
        if ($type -eq 'Binary') { $value = [byte[]]$value }
        Set-ItemProperty -Path $path -Name $name -Value $value -Type $type -ErrorAction Stop
        $script:ok++
    }
    catch { $script:failed++ }
}

function Disable-Svc($name) {
    try {
        $s = Get-Service -Name $name -ErrorAction Stop
        $key = "svc||$name"
        if (-not $saved.ContainsKey($key)) {
            $saved[$key] = [PSCustomObject]@{ Kind = 'svc'; Path = ''; Name = $name; StartType = "$($s.StartType)"; WasRunning = ($s.Status -eq 'Running') }
        }
        Set-Service -Name $name -StartupType Disabled -ErrorAction Stop
        Stop-Service -Name $name -Force -ErrorAction SilentlyContinue
        $script:ok++
    }
    catch { $script:failed++ }
}

function Disable-Tasks($path, $names) {
    foreach ($t in @(Get-ScheduledTask -TaskPath $path -ErrorAction SilentlyContinue)) {
        if ($names -and $names -notcontains $t.TaskName) { continue }
        if ($t.State -eq 'Disabled') { continue }
        try {
            $key = "task|$($t.TaskPath)|$($t.TaskName)"
            if (-not $saved.ContainsKey($key)) { $saved[$key] = [PSCustomObject]@{ Kind = 'task'; Path = $t.TaskPath; Name = $t.TaskName; WasEnabled = $true } }
            Disable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction Stop | Out-Null
            $script:ok++
        }
        catch { $script:failed++ }
    }
}

# ------------------------------------------------------------
# What it will do
# ------------------------------------------------------------
Write-Host @'

SPEEDUP will:
  - Turn off window, menu and taskbar animations, shadows and transparency
  - Turn off Game Bar recording
  - Stop store apps running in the background (Mail and Calendar will only sync when open)
  - Turn off a few rarely needed services: telemetry, maps, retail demo, error reporting
  - Let you choose which startup programs to switch off
  - Delete temporary files older than 7 days (this part can't be undone)

It leaves Windows Defender, Windows Update and everything Windows needs alone.
Reverse the settings with: speedup -undo
'@
if ($deep) {
    Write-Host @'

DEEP MODE also will:
  - Turn off telemetry, tracking, ads, suggestions, Copilot and web results in Start search
  - Disable more services (Xbox, SysMain, location, phone, delivery optimization and others)
  - Disable telemetry scheduled tasks
  - REMOVE built-in apps: Xbox, Phone Link, Teams, Copilot, Mail and Calendar, News, Weather, Maps,
    Clipchamp, Solitaire, Feedback Hub, Get Help and more (the Store, Photos, Calculator and Notepad stay)
  - Removed apps are NOT covered by -undo. Reinstall them from the Microsoft Store.
'@ -ForegroundColor Yellow
}
if (-not $isAdmin) { Write-Host "(Not running as administrator: services, tasks and system-wide settings will be skipped.)" -ForegroundColor DarkGray }
if ((Read-Host 'Apply these changes? [Y/N]') -notmatch '^[Yy]$') { Write-Host 'Nothing changed.'; return }

if ($isAdmin) {
    try { Checkpoint-Computer -Description 'Before speedup' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop; Write-Host 'Restore point created.' -ForegroundColor DarkGray }
    catch { Write-Host 'No restore point (Windows allows one per day, or System Protection is off).' -ForegroundColor DarkGray }
}

# ------------------------------------------------------------
# Visual effects
# ------------------------------------------------------------
Set-Reg 'HKCU:\Control Panel\Desktop' 'UserPreferencesMask' ([byte[]](0x90, 0x12, 0x03, 0x80, 0x10, 0x00, 0x00, 0x00)) 'Binary'
Set-Reg 'HKCU:\Control Panel\Desktop' 'MenuShowDelay' '0' 'String'
Set-Reg 'HKCU:\Control Panel\Desktop' 'DragFullWindows' '0' 'String'
Set-Reg 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' 'String'
Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 2
Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations' 0
Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ListviewAlphaSelect' 0
Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ListviewShadow' 0
Set-Reg 'HKCU:\Software\Microsoft\Windows\DWM' 'EnableAeroPeek' 0
Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0

# ------------------------------------------------------------
# Background work
# ------------------------------------------------------------
Set-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0
Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' 'LetAppsRunInBackground' 2
foreach ($svc in 'DiagTrack', 'MapsBroker', 'RetailDemo', 'WerSvc') { Disable-Svc $svc }

# ------------------------------------------------------------
# Startup programs
# ------------------------------------------------------------
$entries = @()
foreach ($hive in 'HKCU', 'HKLM') {
    $run = "${hive}:\Software\Microsoft\Windows\CurrentVersion\Run"
    $appr = "${hive}:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
    $props = Get-ItemProperty -Path $run -ErrorAction SilentlyContinue
    if (-not $props) { continue }
    foreach ($p in $props.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' }) {
        $state = (Get-ItemProperty -Path $appr -Name $p.Name -ErrorAction SilentlyContinue).($p.Name)
        if ($state -and ($state[0] -band 1)) { continue }
        $entries += [PSCustomObject]@{ Name = $p.Name; Command = $p.Value; Hive = $hive; Approved = $appr }
    }
}
if ($entries.Count -gt 0 -and (Get-Command Out-GridView -ErrorAction SilentlyContinue)) {
    Write-Host "`nChoose startup programs to switch off (Ctrl+click for several, then OK)..." -ForegroundColor Cyan
    $off = @($entries | Out-GridView -PassThru -Title 'Pick startup programs to switch OFF (Cancel to skip)')
    foreach ($e in $off) { Set-Reg $e.Approved $e.Name ([byte[]](3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) 'Binary' }
}
elseif ($entries.Count -eq 0) {
    Write-Host 'No startup programs found to switch off.' -ForegroundColor DarkGray
}

# ------------------------------------------------------------
# Deep mode
# ------------------------------------------------------------
if ($deep) {
    if (-not $isAdmin) {
        Write-Host "`nDeep mode needs an administrator terminal. Skipped." -ForegroundColor Red
    }
    else {
        $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
        $adv = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
        $pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows'
        $tweaks = @(
            @("$pol\DataCollection", 'AllowTelemetry', 0),
            @("$pol\DataCollection", 'DoNotShowFeedbackNotifications', 1),
            @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection', 'AllowTelemetry', 0),
            @("$pol\Windows Error Reporting", 'Disabled', 1),
            @("$pol\AppCompat", 'AITEnable', 0), @("$pol\AppCompat", 'DisableInventory', 1), @("$pol\AppCompat", 'DisableUAR', 1),
            @("$pol\System", 'PublishUserActivities', 0), @("$pol\System", 'UploadUserActivities', 0), @("$pol\System", 'EnableActivityFeed', 0),
            @("$pol\AdvertisingInfo", 'DisabledByGroupPolicy', 1),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo', 'Enabled', 0),
            @("$pol\CloudContent", 'DisableWindowsConsumerFeatures', 1),
            @("$pol\LocationAndSensors", 'DisableLocation', 1),
            @("$pol\Windows Search", 'AllowCortana', 0), @("$pol\Windows Search", 'ConnectedSearchUseWeb', 0), @("$pol\Windows Search", 'DisableWebSearch', 1),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Search', 'BingSearchEnabled', 0),
            @("$pol\WindowsCopilot", 'TurnOffWindowsCopilot', 1), @('HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot', 'TurnOffWindowsCopilot', 1),
            @("$pol\WindowsAI", 'DisableAIDataAnalysis', 1),
            @('HKLM:\SOFTWARE\Policies\Microsoft\Dsh', 'AllowNewsAndInterests', 0),
            @($adv, 'TaskbarDa', 0), @($adv, 'TaskbarMn', 0), @($adv, 'ShowTaskViewButton', 0),
            @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'BackgroundModeEnabled', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'StartupBoostEnabled', 0),
            @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config', 'DODownloadMode', 0),
            @($cdm, 'SystemPaneSuggestionsEnabled', 0), @($cdm, 'SilentInstalledAppsEnabled', 0), @($cdm, 'SoftLandingEnabled', 0),
            @($cdm, 'OemPreInstalledAppsEnabled', 0), @($cdm, 'PreInstalledAppsEnabled', 0), @($cdm, 'RotatingLockScreenOverlayEnabled', 0),
            @($cdm, 'SubscribedContent-338388Enabled', 0), @($cdm, 'SubscribedContent-338389Enabled', 0),
            @($cdm, 'SubscribedContent-353694Enabled', 0), @($cdm, 'SubscribedContent-353696Enabled', 0)
        )
        foreach ($t in $tweaks) { Set-Reg $t[0] $t[1] $t[2] }

        foreach ($svc in 'dmwappushservice', 'SysMain', 'XblAuthManager', 'XblGameSave', 'XboxGipSvc', 'XboxNetApiSvc',
            'Fax', 'WMPNetworkSvc', 'RemoteRegistry', 'lfsvc', 'DoSvc', 'PhoneSvc', 'SEMgrSvc', 'wisvc') { Disable-Svc $svc }
        if ((Read-Host 'Also turn off Windows Search indexing? Saves RAM and disk, but file search gets slower. [Y/N]') -match '^[Yy]$') { Disable-Svc 'WSearch' }

        Disable-Tasks '\Microsoft\Windows\Application Experience\' @('Microsoft Compatibility Appraiser', 'ProgramDataUpdater', 'StartupAppTask')
        Disable-Tasks '\Microsoft\Windows\Customer Experience Improvement Program\' $null
        Disable-Tasks '\Microsoft\Windows\Feedback\Siuf\' $null
        Disable-Tasks '\Microsoft\Windows\Windows Error Reporting\' $null
        Disable-Tasks '\Microsoft\Windows\DiskDiagnostic\' @('Microsoft-Windows-DiskDiagnosticDataCollector')
        Disable-Tasks '\Microsoft\Windows\NetTrace\' $null

        $apps = 'Microsoft.BingNews', 'Microsoft.BingWeather', 'Microsoft.BingSearch', 'Microsoft.GetHelp', 'Microsoft.Getstarted',
        'Microsoft.MicrosoftOfficeHub', 'Microsoft.MicrosoftSolitaireCollection', 'Microsoft.People', 'Microsoft.WindowsFeedbackHub',
        'Microsoft.WindowsMaps', 'Microsoft.Xbox*', 'Microsoft.GamingApp', 'Microsoft.YourPhone', 'Microsoft.ZuneMusic',
        'Microsoft.ZuneVideo', 'Microsoft.549981C3F5F10', 'Clipchamp.Clipchamp', 'MicrosoftTeams', 'MSTeams', 'Microsoft.Copilot',
        'Microsoft.WindowsCommunicationsApps', 'Microsoft.SkypeApp', 'Microsoft.MixedReality.Portal', 'Microsoft.Todos',
        'Microsoft.PowerAutomateDesktop', 'Microsoft.OutlookForWindows', 'Microsoft.Windows.DevHome', 'MicrosoftCorporationII.MicrosoftFamily'
        $removed = 0
        foreach ($a in $apps) {
            try {
                $found = @(Get-AppxPackage -AllUsers -Name $a -ErrorAction SilentlyContinue)
                $found | Remove-AppxPackage -AllUsers -ErrorAction SilentlyContinue
                Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like $a } |
                Remove-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Out-Null
                $removed += $found.Count
            }
            catch { }
        }
        Write-Host "`nRemoved $removed built-in app(s)." -ForegroundColor Green
    }
}

# ------------------------------------------------------------
# Temp files
# ------------------------------------------------------------
Get-ChildItem -Path $env:TEMP -Force -ErrorAction SilentlyContinue |
Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-7) } |
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

Save-Backup
Write-Host "`nDone: $($script:ok) change(s) applied, $($script:failed) skipped (usually needs an administrator terminal)." -ForegroundColor Green

if ($deep -and $isAdmin) {
    Write-Host "`nBiggest memory users right now (restart to see the full effect):" -ForegroundColor Cyan
    Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 8 Name, @{ n = 'MB'; e = { [int]($_.WorkingSet64 / 1MB) } } | Format-Table -AutoSize | Out-Host
}
Write-Host "Sign out and back in (or restart) to see the effects. Undo with: speedup -undo" -ForegroundColor Yellow