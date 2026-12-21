<#
.SYNOPSIS
    Live battery stats, power draw, voltage and health. Tip: 'battery -r' opens Windows' full battery report.
.CATEGORY
    Monitoring
#>

# Options:  battery -once  one reading, then exit
#           battery -r     open Windows' own full battery report
$once = $false
$report = $false
foreach ($a in $args) {
    switch -regex ([string]$a) {
        '^--?once$' { $once = $true }
        '^--?r$' { $report = $true }
        default {
            Write-Host "Unknown option: $a`nUse: battery, battery -once, or battery -r" -ForegroundColor Red
            return
        }
    }
}

# Desktops have no battery
$packs = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
if (-not $packs) {
    Write-Host "No battery found. This looks like a desktop PC." -ForegroundColor Yellow
    return
}

if ($report) {
    $file = Join-Path $env:TEMP 'battery-report.html'
    powercfg /batteryreport /output $file | Out-Null
    if (Test-Path $file) { Start-Process $file } else { Write-Host "Could not create the battery report." -ForegroundColor Red }
    return
}

# Factory capacity of each battery (mWh)
$design = @{}
foreach ($s in @(Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStaticData -ErrorAction SilentlyContinue)) {
    if ($s.DesignedCapacity) { $design[$s.InstanceName] = [int]$s.DesignedCapacity }
}
$fallbackDesign = $null
if ($design.Count -eq 0) {
    try {
        $tempFile = Join-Path $env:TEMP 'batteryreport_temp.xml'
        powercfg /batteryreport /XML /output $tempFile | Out-Null
        if (Test-Path $tempFile) {
            if ((Get-Content $tempFile -Raw) -match '<DesignCapacity>(\d+)</DesignCapacity>') { $fallbackDesign = [int]$Matches[1] }
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }
    catch { }
}

function New-Line($Text, $Color = 'Gray') { [PSCustomObject]@{ Text = $Text; Color = $Color } }

function Get-BatteryLines {
    $out = @()
    $bs = @(Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStatus -ErrorAction SilentlyContinue)
    $full = @(Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryFullChargedCapacity -ErrorAction SilentlyContinue)
    $win = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)

    # Windows reports 71582788 when it does not know the time left
    $mins = $win | Where-Object { $_.EstimatedRunTime -and $_.EstimatedRunTime -lt 71582788 } |
    Select-Object -First 1 -ExpandProperty EstimatedRunTime
    $runText = if ($mins) { '{0}h {1}m' -f [math]::Floor($mins / 60), ($mins % 60) } else { 'Not available (plugged in or still calculating)' }

    $out += New-Line '============================================================' 'Cyan'
    $out += New-Line '                     BATTERY DIAGNOSTIC                     ' 'Cyan'
    $out += New-Line '============================================================' 'Cyan'

    if (-not $bs) {
        $out += New-Line "Charge:               $($win[0].EstimatedChargeRemaining)%"
        $out += New-Line "Time Remaining:       $runText"
        $out += New-Line 'Detailed stats are not available on this PC.' 'DarkGray'
        return $out
    }

    for ($i = 0; $i -lt $bs.Count; $i++) {
        $b = $bs[$i]
        if ($bs.Count -gt 1) { $out += New-Line "--- Battery $($i + 1) of $($bs.Count) ---" 'DarkYellow' }

        $status = if ($b.Charging) { 'Charging' }
        elseif ($b.Discharging) { 'Discharging' }
        elseif ($b.PowerOnline) { 'Plugged in (not charging)' }
        else { 'Idle' }
        $rate = if ($b.Charging) { $b.ChargeRate } elseif ($b.Discharging) { $b.DischargeRate } else { 0 }
        $watts = [math]::Round(([double]$rate) / 1000, 1)
        if ($b.Discharging) { $watts = - $watts }
        $volts = [math]::Round(([double]$b.Voltage) / 1000, 2)

        $f = $full | Where-Object InstanceName -eq $b.InstanceName | Select-Object -First 1
        $fullCap = if ($f) { [int]$f.FullChargedCapacity } else { 0 }
        $dCap = $design[$b.InstanceName]
        if (-not $dCap -and $i -eq 0) { $dCap = $fallbackDesign }

        $charge = if ($fullCap -and $b.RemainingCapacity) { [math]::Min(100, [math]::Round(($b.RemainingCapacity / $fullCap) * 100)) }
        else { $win[[math]::Min($i, $win.Count - 1)].EstimatedChargeRemaining }
        $chargeColor = if ($b.Discharging -and $charge -le 15) { 'Red' } elseif ($b.Discharging -and $charge -le 30) { 'Yellow' } else { 'Gray' }

        $out += New-Line "Status:               $status"
        $out += New-Line "Power Draw / Charge:  $watts W"
        $out += New-Line "Voltage:              $volts V"
        $out += New-Line "Current Charge:       $charge%" $chargeColor
        $out += New-Line "Time Remaining:       $runText"

        if ($dCap -and $fullCap) {
            $health = [math]::Round(($fullCap / $dCap) * 100, 1)
            $wear = [math]::Max(0, [math]::Round(100 - $health, 1))
            $label, $color = if ($health -ge 80) { 'Good', 'Green' } elseif ($health -ge 60) { 'Fair', 'Yellow' } else { 'Replace soon', 'Red' }
            $out += New-Line ''
            $out += New-Line "Health:               $label" $color
            $out += New-Line "Capacity:             $health% ($fullCap mWh of $dCap mWh)"
            $out += New-Line "Wear:                 $wear% lost from new"
        }
        else {
            $out += New-Line ''
            $out += New-Line 'Health:               Not available on this PC' 'DarkGray'
        }
    }
    $out
}

# ---- One reading ----
if ($once) {
    foreach ($line in Get-BatteryLines) { Write-Host $line.Text -ForegroundColor $line.Color }
    return
}

# ---- Live view ----
[Console]::CursorVisible = $false
Clear-Host
try {
    while ($true) {
        $lines = @(Get-BatteryLines)
        $lines += New-Line ''
        $lines += New-Line '============================================================' 'Cyan'
        $lines += New-Line "(Refreshes every 2s, Ctrl+C to exit. Tip: 'battery -r' opens Windows' full battery report)" 'DarkGray'

        $width = [Math]::Max(20, [Console]::WindowWidth - 1)
        [Console]::SetCursorPosition(0, 0)
        foreach ($line in $lines) {
            $text = if ($line.Text.Length -gt $width) { $line.Text.Substring(0, $width) } else { $line.Text.PadRight($width) }
            Write-Host $text -ForegroundColor $line.Color
        }
        Start-Sleep -Seconds 2
    }
}
finally {
    [Console]::CursorVisible = $true
}