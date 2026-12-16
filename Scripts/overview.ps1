<#
.SYNOPSIS
    Live system overview with alerts. 'overview -once' for one reading, 'overview -clear' removes dead desktop shortcuts.
.CATEGORY
    Monitoring
#>

# Options:  overview          live view (Ctrl+C to stop)
#           overview -once    one reading, then exit
#           overview -clear   find desktop shortcuts whose target is gone, and recycle them
$once = $false
$clear = $false
foreach ($a in $args) {
    switch -regex ([string]$a) {
        '^--?once$' { $once = $true }
        '^--?clear$' { $clear = $true }
        default {
            Write-Host "Unknown option: $a`nUse: overview, overview -once, or overview -clear" -ForegroundColor Red
            return
        }
    }
}

# ---- Dead desktop shortcuts ----
function Invoke-Clear {
    $shell = New-Object -ComObject WScript.Shell
    $folders = @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory')) |
    Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique

    $dead = foreach ($folder in $folders) {
        foreach ($lnk in Get-ChildItem -LiteralPath $folder -Filter '*.lnk' -File -Force -ErrorAction SilentlyContinue) {
            if ($lnk.Extension -ne '.lnk') { continue }
            try { $target = $shell.CreateShortcut($lnk.FullName).TargetPath } catch { continue }
            if (-not $target) { continue }                       # apps, Control Panel and other special items
            if ($target -match '^\\\\') { continue }             # network paths may only be offline
            $root = [IO.Path]::GetPathRoot($target)
            if (-not $root -or -not [IO.Directory]::Exists($root)) { continue }   # drive not connected
            if ([IO.File]::Exists($target) -or [IO.Directory]::Exists($target)) { continue }
            [PSCustomObject]@{ Name = $lnk.Name; Target = $target; Path = $lnk.FullName }
        }
    }

    if (-not $dead) {
        Write-Host "No dead shortcuts found on your desktop." -ForegroundColor Green
        return
    }

    Write-Host "`nShortcuts whose target no longer exists:" -ForegroundColor Yellow
    foreach ($d in $dead) {
        Write-Host "  $($d.Name)" -ForegroundColor White
        Write-Host "      pointed to: $($d.Target)" -ForegroundColor DarkGray
    }
    if ((Read-Host "`nType yes to send these $(@($dead).Count) shortcut(s) to the Recycle Bin") -ne 'yes') {
        Write-Host "Nothing was deleted."
        return
    }

    Add-Type -AssemblyName Microsoft.VisualBasic
    foreach ($d in $dead) {
        try {
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($d.Path, 'OnlyErrorDialogs', 'SendToRecycleBin')
            Write-Host "Recycled: $($d.Name)" -ForegroundColor Green
        }
        catch {
            Write-Warning "Could not delete $($d.Name): $($_.Exception.Message) (shortcuts on the shared desktop need an administrator terminal)"
        }
    }
}

if ($clear) { Invoke-Clear; return }

# ---- Live overview ----
$deg = [char]176
$cores = [Environment]::ProcessorCount
$script:prevCpu = @{}
$script:prevTime = $null
$script:prevCount = 0
$script:facts = @{}

function New-Line($Text, $Color = 'Gray') { [PSCustomObject]@{ Text = $Text; Color = $Color } }

# What is using the CPU right now (compares with the last reading)
function Get-TopProcesses {
    $now = [datetime]::UtcNow
    $current = @{}
    $rows = foreach ($p in Get-Process -ErrorAction SilentlyContinue) {
        if ($p.Id -eq 0) { continue }
        $cpu = $p.CPU
        if ($null -eq $cpu) { continue }
        $current[$p.Id] = $cpu
        if ($script:prevTime -and $script:prevCpu.ContainsKey($p.Id)) {
            $secs = ($now - $script:prevTime).TotalSeconds
            if ($secs -gt 0) {
                [PSCustomObject]@{
                    Name  = $p.ProcessName
                    Pct   = [math]::Max(0, [math]::Round((($cpu - $script:prevCpu[$p.Id]) / $secs / $cores) * 100, 1))
                    RamMB = [math]::Round($p.WorkingSet64 / 1MB)
                }
            }
        }
    }
    $script:prevCpu = $current
    $script:prevTime = $now
    $rows | Sort-Object Pct -Descending | Select-Object -First 3
}

function Get-OverviewLines {
    $out = @()
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $cpuLoad = [double](Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction SilentlyContinue).PercentProcessorTime
    $script:facts = @{ Cpu = $cpuLoad; Ram = 0; Watts = 0; Discharging = $false; LowDisks = @() }

    $out += New-Line '============================================================' 'Cyan'
    $out += New-Line '                     SYSTEM OVERVIEW                        ' 'Cyan'
    $out += New-Line '============================================================' 'Cyan'

    # Battery (hidden on desktops)
    $win = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    if ($win) {
        $bs = Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStatus -ErrorAction SilentlyContinue | Select-Object -First 1
        $status = 'Plugged in'
        $watts = 0.0
        if ($bs.Charging) {
            $status = 'Charging'
            $watts = [math]::Round(([double]$bs.ChargeRate) / 1000, 1)
        }
        elseif ($bs.Discharging) {
            $status = 'Discharging'
            $watts = - [math]::Round(([double]$bs.DischargeRate) / 1000, 1)
            $script:facts.Discharging = $true
        }
        $script:facts.Watts = $watts
        $mins = $win[0].EstimatedRunTime
        $time = if ($mins -and $mins -lt 71582788) { '{0}h {1}m' -f [math]::Floor($mins / 60), ($mins % 60) } else { 'N/A' }
        $out += New-Line '=== Battery ==='
        $out += New-Line "Status:              $status"
        $out += New-Line "Charge:              $($win[0].EstimatedChargeRemaining)%"
        $out += New-Line "Power:               $watts W"
        $out += New-Line "Time Remaining:      $time"
        $out += New-Line "(Type 'battery' for wear and health details)" 'DarkGray'
        $out += New-Line ''
    }

    # CPU and uptime
    $uptime = (Get-Date) - $os.LastBootUpTime
    $cpuColor = if ($cpuLoad -ge 80) { 'Yellow' } else { 'Gray' }
    $out += New-Line '=== CPU & Uptime ==='
    $out += New-Line "Load:                $cpuLoad%" $cpuColor
    try {
        $zone = Get-CimInstance -Namespace 'root\wmi' -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop | Select-Object -First 1
        $c = [math]::Round(($zone.CurrentTemperature / 10) - 273.15, 1)
        if ($c -gt 10 -and $c -lt 120) { $out += New-Line "Temp:                $c $($deg)C (ACPI sensor, may not be the CPU)" }
    }
    catch { }
    $out += New-Line ("Uptime:              {0}d {1}h {2}m" -f $uptime.Days, $uptime.Hours, $uptime.Minutes)
    $out += New-Line ''

    # Memory and disks
    $totalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
    $usedGB = [math]::Round($totalGB - ($os.FreePhysicalMemory / 1MB), 2)
    $ramPct = [math]::Round(($usedGB / $totalGB) * 100, 1)
    $script:facts.Ram = $ramPct
    $ramColor = if ($ramPct -ge 80) { 'Yellow' } else { 'Gray' }
    $out += New-Line '=== Memory & Disks ==='
    $out += New-Line "RAM Used:            $usedGB GB / $totalGB GB ($ramPct%)" $ramColor
    foreach ($d in Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3') {
        if (-not $d.Size) { continue }
        $freePct = [math]::Round(($d.FreeSpace / $d.Size) * 100, 1)
        $color = if ($freePct -lt 10) { 'Yellow'; $script:facts.LowDisks += $d.DeviceID } else { 'Gray' }
        $out += New-Line ("Disk {0} Free:        {1} GB / {2} GB ({3}%)" -f $d.DeviceID, [math]::Round($d.FreeSpace / 1GB, 1), [math]::Round($d.Size / 1GB, 1), $freePct) $color
    }
    $out += New-Line ''

    # Top processes
    $out += New-Line '=== Using the CPU right now ==='
    $top = @(Get-TopProcesses)
    if (-not $top) { $out += New-Line 'Measuring...' 'DarkGray' }
    foreach ($t in $top) { $out += New-Line ("{0,-24} {1,6}%  {2,7} MB" -f $t.Name, $t.Pct, $t.RamMB) }
    $out
}

# ---- One reading ----
if ($once) {
    $null = Get-TopProcesses
    Start-Sleep -Seconds 1
    foreach ($line in Get-OverviewLines) { Write-Host $line.Text -ForegroundColor $line.Color }
    return
}

# ---- Live view with alerts ----
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$notifyIcon = [System.Windows.Forms.NotifyIcon]::new()
$notifyIcon.Icon = [System.Drawing.SystemIcons]::Information
$notifyIcon.Visible = $true
# Removes the tray icon even if the window is closed instead of Ctrl+C
Register-EngineEvent -SourceIdentifier PowerShell.Exiting -MessageData $notifyIcon -Action { $Event.MessageData.Dispose() } | Out-Null

$alerted = @{}
function Test-Alert($Key, [bool]$Condition, $Title, $Message) {
    if ($Condition) {
        if (-not $alerted[$Key]) {
            $notifyIcon.BalloonTipTitle = $Title
            $notifyIcon.BalloonTipText = $Message
            $notifyIcon.ShowBalloonTip(5000)
            $alerted[$Key] = $true
        }
    }
    else {
        $alerted[$Key] = $false
    }
}

[Console]::CursorVisible = $false
Clear-Host
try {
    while ($true) {
        $lines = @(Get-OverviewLines)
        $lines += New-Line ''
        $lines += New-Line '============================================================' 'Cyan'
        $lines += New-Line '(Refreshes every 3s, alerts on, Ctrl+C to stop. Try: overview -once, overview -clear)' 'DarkGray'

        $f = $script:facts
        Test-Alert 'ram' ($f.Ram -ge 80) 'High RAM Usage' "RAM is at $($f.Ram)%"
        Test-Alert 'drain' ($f.Discharging -and [math]::Abs($f.Watts) -ge 15 -and $f.Cpu -le 20) 'Unusual Battery Drain' "Discharging at $([math]::Abs($f.Watts))W while the CPU is only at $($f.Cpu)%. Check for background programs."
        Test-Alert 'disk' ($f.LowDisks.Count -gt 0) 'Low Disk Space' "Less than 10% free on: $($f.LowDisks -join ', ')"

        $width = [Math]::Max(20, [Console]::WindowWidth - 1)
        [Console]::SetCursorPosition(0, 0)
        foreach ($line in $lines) {
            $text = if ($line.Text.Length -gt $width) { $line.Text.Substring(0, $width) } else { $line.Text.PadRight($width) }
            Write-Host $text -ForegroundColor $line.Color
        }
        for ($i = $lines.Count; $i -lt $script:prevCount; $i++) { Write-Host ''.PadRight($width) }
        $script:prevCount = $lines.Count

        Start-Sleep -Seconds 3
    }
}
finally {
    [Console]::CursorVisible = $true
    Unregister-Event -SourceIdentifier PowerShell.Exiting -ErrorAction SilentlyContinue
    $notifyIcon.Dispose()
}