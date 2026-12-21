Clear-Host
$scriptDir = $PSScriptRoot

Write-Host "==========================================================================================" -ForegroundColor Cyan
Write-Host "                                POWERSHELL TOOLKIT DASHBOARD                              " -ForegroundColor Cyan
Write-Host "==========================================================================================" -ForegroundColor Cyan
$verFile = Join-Path $scriptDir "version.txt"
$toolkitVersion = if (Test-Path $verFile) { (Get-Content $verFile -Raw).Trim() } else { "unknown" }
Write-Host "Version: $toolkitVersion   |   Directory: $scriptDir" -ForegroundColor DarkGray
Write-Host "Shortcuts: Type 'T' or 'home' for Dashboard  |  Type 'cmdlog' for Command History`n" -ForegroundColor DarkGray
Write-Host "To remove the toolkit, type 'uninstall' - don't delete this folder by hand, it won't undo your PATH or execution policy changes.`n" -ForegroundColor DarkYellow
Write-Host "To check for a new version, type 'update' (it only connects to GitHub when you run it).`n" -ForegroundColor DarkYellow
Write-Host "Prefer a window? Type 'gui' for the dashboard, 'gui -h' for its help, 'gui -stop' to close it." -ForegroundColor Cyan
Write-Host "If the dashboard lags, press Ctrl+Shift+6 inside it to shut it down, or type 'gui -stop' here.`n" -ForegroundColor Cyan

# Built-in description registry
$defaults = @{
    "battery"       = @{ Cat = "Monitoring";  Desc = "Live battery stats, power draw, voltage, and health wear level." }
    "diskkill"      = @{ Cat = "App Control"; Desc = "Close high I/O apps and prevent them from reopening." }
    "diskwatch"     = @{ Cat = "Monitoring";  Desc = "Live view of top apps generating disk and network I/O." }
    "elevate"       = @{ Cat = "App Control"; Desc = "Open an elevated Administrator terminal in current folder." }
    "export"        = @{ Cat = "Maintenance"; Desc = "Export entire toolkit into a portable setup file on Desktop." }
    "filescan"      = @{ Cat = "File Search"; Desc = "Find files by name, age or folder. Type 'filescan -h'." }
    "f" = @{ Cat = "File Search"; Desc = "Short form for filescan"}
    "off"           = @{ Cat = "App Control"; Desc = "Turn system features off." }
    "on"            = @{ Cat = "App Control"; Desc = "Turn system features on." }
    "flushnet"      = @{ Cat = "Maintenance"; Desc = "Flushes DNS, resets ARP cache, clears NetBIOS, and renews IP lease." }
    "internetspeed" = @{ Cat = "Monitoring";  Desc = "High-accuracy download speed test, true ICMP latency, and jitter." }
    "lockhunt"      = @{ Cat = "App Control"; Desc = "Find and terminate processes locking a stuck file or folder." }
    "overview"      = @{ Cat = "Monitoring";  Desc = "Full dashboard: battery, CPU, RAM, disk, uptime, and alerts." }
    "portwatch"     = @{ Cat = "App Control"; Desc = "Find which process is occupying a port and optionally kill it." }
    "quickclean"    = @{ Cat = "Maintenance"; Desc = "Deep clean temp files, Windows Update cache, crash dumps, and Recycle Bin." }
    "ramkill"       = @{ Cat = "App Control"; Desc = "Close top 3 RAM apps + watchdog to prevent reopen." }
    "ramtop"        = @{ Cat = "App Control"; Desc = "Popup showing top 3 RAM-consuming apps." }
    "sysaudit"      = @{ Cat = "Monitoring";  Desc = "Security posture check: Antivirus, Firewall, BitLocker, and UAC." }
    "underhood"     = @{ Cat = "Dev Tools";   Desc = "Inspect, edit, and test ANY script in the toolkit." }
    "uninstall"     = @{ Cat = "Maintenance"; Desc = "Removes the toolkit: files, PATH entry, and execution policy restore." }
    "cmdlog"        = @{ Cat = "Monitoring";  Desc = "Command history (replaces 'history')." }
    "update"        = @{ Cat = "Maintenance"; Desc = "Update the toolkit. Type 'update -h'." }
}

# Exclude internal shortcuts from cluttering the A-Z list
$files = Get-ChildItem -Path $scriptDir -Filter "*.ps1" -File -ErrorAction SilentlyContinue |
    Where-Object { $_.BaseName -notmatch '^(t|home|toolkit|sudoon|sudooff)$' }

$catalog = [System.Collections.Generic.List[PSCustomObject]]::new()

foreach ($file in $files) {
    $name = $file.BaseName.ToLower()
    $content = Get-Content $file.FullName -Raw -ErrorAction SilentlyContinue

    $synopsis = ""
    $category = ""

    if ($content -match '(?si)\.SYNOPSIS\s*\r?\n\s*(.*?)(?=\r?\n\s*(\.[a-z]+|#>))') {
        $synopsis = ($matches[1].Trim() -split "[\r\n]+")[0].Trim()
    }

    if ($content -match '(?si)\.CATEGORY\s*\r?\n\s*(.*?)(?=\r?\n\s*(\.[a-z]+|#>))') {
        $category = ($matches[1].Trim() -split "[\r\n]+")[0].Trim()
    }

    if ([string]::IsNullOrWhiteSpace($synopsis) -and $defaults.ContainsKey($name)) {
        $synopsis = $defaults[$name].Desc
    }
    if ([string]::IsNullOrWhiteSpace($category) -and $defaults.ContainsKey($name)) {
        $category = $defaults[$name].Cat
    }

    if ([string]::IsNullOrWhiteSpace($synopsis)) { $synopsis = "Custom script in $scriptDir" }
    if ([string]::IsNullOrWhiteSpace($category)) { $category = "General" }

    $catalog.Add([PSCustomObject]@{
        Name        = $file.BaseName
        Category    = $category
        Description = $synopsis
    })
}

# Strict Global Alphabetical Sort (A to Z) across ALL items
$sortedAll = $catalog | Sort-Object Name

Write-Host ("{0,-15} | {1,-13} | {2}" -f "COMMAND", "CATEGORY", "DESCRIPTION") -ForegroundColor DarkYellow
Write-Host ("-" * 90) -ForegroundColor DarkGray

foreach ($item in $sortedAll) {
    Write-Host ("{0,-15}" -f $item.Name) -ForegroundColor Green -NoNewline
    Write-Host " | " -ForegroundColor DarkGray -NoNewline
    Write-Host ("{0,-13}" -f $item.Category) -ForegroundColor Cyan -NoNewline
    Write-Host " | " -ForegroundColor DarkGray -NoNewline
    Write-Host $item.Description -ForegroundColor Gray
}

Write-Host ("-" * 90) -ForegroundColor DarkGray
Write-Host "Tip: Type 'underhood <command>' to view code or test parameters." -ForegroundColor DarkGray

Write-Host "`nWHAT'S NEW" -ForegroundColor Yellow
Write-Host @'
  filescan   Faster. Ages are in DAYS. -a is now accessed time, -d is all drives.
             New: -c compare dates, -s system files, -f pick folder, . this folder,
             -o save CSV, -r largest first, -u duplicates, -x recycle, !3 open result
  update     New: -Check what's new, -0.5 update to a version, -Revert, -h help.
             You can now tick which scripts to install.
  installer  Can download the toolkit by itself. Uninstall now asks first.
  removed    sudo, sudoon, sudooff, battery-monitor, history (now cmdlog)
'@ -ForegroundColor Gray
Write-Host ""

