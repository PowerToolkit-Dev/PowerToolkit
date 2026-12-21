<#
.SYNOPSIS
    Printer helper: queue, spooler, status, ping, broken-setup check and fixes. Type 'printer' for a numbered menu.
.CATEGORY
    Maintenance
#>

# Switches (or just type 'printer' and pick a number):
#   -v  queue window, type a number to cancel a job      -r  restart the spooler
#   -s  printer status and network search                -p  ping a printer
#   -b  find broken setups

$isAdmin = [Security.Principal.WindowsPrincipal]::new(
    [Security.Principal.WindowsIdentity]::GetCurrent()
).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$PrinterVersion = '0.5'

$windowAction = $null
$switchAction = $null
$script:ipArg = $null
$switchMap = @{ v = 'queue'; r = 'restart'; s = 'status'; p = 'ping'; b = 'broken' }

for ($i = 0; $i -lt $args.Count; $i++) {
    $t = [string]$args[$i]
    if ($t -match '^--?version$') { Write-Host "printer version $PrinterVersion"; return }
    if ($t -eq '-window' -and $i + 1 -lt $args.Count) { $i++; $windowAction = [string]$args[$i]; continue }
    if ($t -eq '-ip' -and $i + 1 -lt $args.Count) { $i++; $script:ipArg = [string]$args[$i]; continue }
    if ($t -match '^--?[vrspb]$') { $switchAction = $switchMap[$t.TrimStart('-')]; continue }
    Write-Host "Unknown option: $t`nUse: printer (menu), or one of -v -r -s -p -b" -ForegroundColor Red
    return
}

$needsAdmin = @('restart', 'clear', 'drivers', 'wsd', 'add')
$ownWindow = @('queue', 'status', 'ping')
$okStatus = '^(Normal|Idle|Printing|Busy|Processing|Initializing|WarmingUp|PowerSave|Waiting|IOActive|Ready)$'

# ------------------------------------------------------------
# Helpers
# ------------------------------------------------------------
function Open-Window($action) {
    Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-window', $action
}

function Start-Elevated($action, $ip = $null) {
    Write-Host "This needs administrator rights." -ForegroundColor Yellow
    if ((Read-Host "Open an administrator window to do it? [Y/N]") -notmatch '^[Yy]$') { return }
    $list = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-window', $action)
    if ($ip) { $list += '-ip'; $list += $ip }
    try { Start-Process powershell -Verb RunAs -ErrorAction Stop -ArgumentList $list }
    catch { Write-Host "Cancelled or blocked: $($_.Exception.Message)" -ForegroundColor Red }
}

function Write-SpoolerLine {
    $s = Get-Service -Name Spooler -ErrorAction SilentlyContinue
    if (-not $s) { Write-Host "Spooler:  not found" -ForegroundColor Red; return }
    $color = if ("$($s.Status)" -eq 'Running') { 'Green' } else { 'Red' }
    Write-Host "Spooler:  $($s.Status)" -ForegroundColor $color
}

function Test-TcpPort($addr, $port, $ms = 1000) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $t = $c.ConnectAsync($addr, $port)
        if ($t.Wait($ms) -and $c.Connected) { return $true }
    }
    catch { }
    finally { $c.Close() }
    return $false
}

function Select-FromList($items, [scriptblock]$label, $prompt) {
    for ($i = 0; $i -lt $items.Count; $i++) {
        Write-Host ("[{0}] {1}" -f ($i + 1), (& $label $items[$i]))
    }
    $in = Read-Host $prompt
    if ($in -match '^\d+$' -and [int]$in -ge 1 -and [int]$in -le $items.Count) { return $items[[int]$in - 1] }
    return $null
}

function Get-PrinterInfo {
    $ports = @{}
    foreach ($p in Get-PrinterPort -ErrorAction SilentlyContinue) { $ports[$p.Name] = $p }
    $cim = @{}
    foreach ($c in Get-CimInstance -ClassName Win32_Printer -ErrorAction SilentlyContinue) { $cim[$c.Name] = $c }

    foreach ($pr in Get-Printer -ErrorAction SilentlyContinue) {
        $c = $cim[$pr.Name]
        $port = $ports[$pr.PortName]
        $pn = [string]$pr.PortName
        $virtual = ($pr.DriverName -match 'Print To PDF|XPS Document Writer|OneNote|Fax') -or ($pn -match '^(PORTPROMPT:|nul:|FILE:|SHRFAX:|XPSPort:)$')

        $address = $null
        if ("$($pr.Type)" -eq 'Connection' -and $pr.ComputerName) { $address = $pr.ComputerName }
        elseif ($port -and $port.PrinterHostAddress) { $address = $port.PrinterHostAddress }
        elseif ($pn -match '^https?://\[?([^/:\]]+)') { $address = $Matches[1] }
        elseif ($pn -match '^\\\\([^\\]+)\\') { $address = $Matches[1] }

        $kind = if ($virtual) { 'Virtual' }
        elseif ("$($pr.Type)" -eq 'Connection') { 'Shared' }
        elseif ($pn -match '^WSD') { 'WSD' }
        elseif ($pn -match '^https?://') { 'IPP' }
        elseif ($pn -match '^(USB|DOT4|LPT|COM)\d') { 'USB/local' }
        elseif ($address) { 'TCP/IP' }
        else { 'Other' }

        $status = "$($pr.PrinterStatus)"
        if ($c -and $c.WorkOffline) { $status = 'Offline' }

        [PSCustomObject]@{
            Default = $(if ($c -and $c.Default) { '*' } else { '' })
            Name    = $pr.Name
            Status  = $status
            Kind    = $kind
            Port    = $pn
            Address = $address
            Driver  = $pr.DriverName
            Virtual = [bool]$virtual
        }
    }
}

function Get-AllJobs {
    foreach ($pr in Get-Printer -ErrorAction SilentlyContinue) {
        foreach ($j in Get-PrintJob -PrinterObject $pr -ErrorAction SilentlyContinue) { $j }
    }
}

function Test-JobStuck($j) {
    $status = "$($j.JobStatus)"
    $age = if ($j.SubmittedTime) { ((Get-Date) - $j.SubmittedTime).TotalMinutes } else { 0 }
    ($status -match 'Error|Offline|PaperOut|Blocked|UserIntervention|Retained') -or ($age -ge 15 -and $status -notmatch 'Printing')
}

# ------------------------------------------------------------
# 1. Queue (-v): see jobs, type a number to cancel one
# ------------------------------------------------------------
function Show-Queue {
    $Host.UI.RawUI.WindowTitle = 'Printer queue'
    while ($true) {
        Clear-Host
        Write-Host '=== PRINT QUEUE ===' -ForegroundColor Cyan
        Write-SpoolerLine
        Write-Host ''
        $jobs = @(Get-AllJobs | Sort-Object SubmittedTime)
        if (-not $jobs) { Write-Host 'No jobs waiting.' -ForegroundColor Green }
        for ($i = 0; $i -lt $jobs.Count; $i++) {
            $j = $jobs[$i]
            $status = "$($j.JobStatus)"
            $age = if ($j.SubmittedTime) { [int]((Get-Date) - $j.SubmittedTime).TotalMinutes } else { 0 }
            $stuck = Test-JobStuck $j
            $note = if ($status -match 'Printing') { '  <- printing now' } elseif ($stuck) { '  <- looks stuck' } else { '' }
            $color = if ($stuck) { 'Yellow' } elseif ($status -match 'Printing') { 'Green' } else { 'Gray' }
            Write-Host ('[{0}] {1}  |  {2}  |  {3}  |  {4}  |  {5} min{6}' -f ($i + 1), $j.DocumentName, $j.PrinterName, $j.UserName, $status, $age, $note) -ForegroundColor $color
        }
        Write-Host ''
        $in = Read-Host 'Type a job number to cancel it, Enter to refresh, Q to quit'
        if ($in -match '^[Qq]$') { return }
        if ($in -match '^\d+$' -and [int]$in -ge 1 -and [int]$in -le $jobs.Count) {
            $j = $jobs[[int]$in - 1]
            try {
                Remove-PrintJob -PrinterName $j.PrinterName -ID $j.ID -ErrorAction Stop
                Write-Host "Cancelled: $($j.DocumentName)" -ForegroundColor Green
            }
            catch {
                Write-Host "Could not cancel it: $($_.Exception.Message)" -ForegroundColor Red
                Write-Host "Jobs from other users need an administrator window. Menu option 6 clears the whole queue." -ForegroundColor DarkGray
            }
            Start-Sleep -Milliseconds 1200
        }
    }
}

# ------------------------------------------------------------
# 2. Restart spooler (-r), then open the queue
# ------------------------------------------------------------
function Restart-SpoolerAction {
    try {
        Restart-Service -Name Spooler -Force -ErrorAction Stop
        Write-Host "Spooler restarted." -ForegroundColor Green
    }
    catch {
        Write-Host "Could not restart the spooler: $($_.Exception.Message)" -ForegroundColor Red
        return
    }
    Open-Window 'queue'
}

# ------------------------------------------------------------
# 3. Status (-s): installed printers, plus ones found on the network
# ------------------------------------------------------------
function Get-LocalSubnet {
    $route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object RouteMetric | Select-Object -First 1
    if (-not $route) { return $null }
    $ip = Get-NetIPAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1
    if (-not $ip) { return $null }
    [PSCustomObject]@{ Self = $ip.IPAddress; Base = ($ip.IPAddress -replace '\.\d+$', '') }
}

function Find-NetworkPrinters($exclude) {
    $net = Get-LocalSubnet
    if (-not $net) { return @() }
    $hits = @{}
    foreach ($port in 9100, 631, 515) {
        $tasks = @()
        foreach ($n in 1..254) {
            $ip = "$($net.Base).$n"
            if ($ip -eq $net.Self -or $exclude -contains $ip) { continue }
            $c = New-Object System.Net.Sockets.TcpClient
            $tasks += [PSCustomObject]@{ Ip = $ip; Client = $c; Task = $c.ConnectAsync($ip, $port) }
        }
        try { [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($tasks | ForEach-Object { $_.Task }), 1500) } catch { }
        foreach ($t in $tasks) {
            if ($t.Task.Status -eq 'RanToCompletion' -and $t.Client.Connected) {
                if (-not $hits.ContainsKey($t.Ip)) { $hits[$t.Ip] = @() }
                $hits[$t.Ip] += $port
            }
            $t.Client.Close()
        }
    }
    foreach ($ip in ($hits.Keys | Sort-Object { [version]$_ })) {
        $name = ''
        try {
            $d = [System.Net.Dns]::GetHostEntryAsync($ip)
            if ($d.Wait(1000)) { $name = $d.Result.HostName }
        }
        catch { }
        [PSCustomObject]@{ Ip = $ip; Name = $name; Ports = ($hits[$ip] -join ', ') }
    }
}

function Add-NetworkPrinter($ip) {
    if (-not $ip) { $ip = Read-Host 'IP address of the printer' }
    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($ip, [ref]$parsed) -or $parsed.AddressFamily -ne 'InterNetwork') {
        Write-Host "That is not an IPv4 address." -ForegroundColor Red
        return
    }
    $raw = Test-TcpPort $ip 9100
    $lpr = Test-TcpPort $ip 515
    if (-not ($raw -or $lpr)) {
        Write-Host "This device does not take print jobs on the usual ports (9100 or 515)." -ForegroundColor Yellow
        Write-Host "It may only support IPP. Use Settings > Bluetooth & devices > Printers & scanners > Add device instead." -ForegroundColor DarkGray
        return
    }
    $have = @(Get-PrinterDriver -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    $driver = 'Microsoft PCL6 Class Driver', 'Microsoft PS Class Driver', 'Generic / Text Only' | Where-Object { $have -contains $_ } | Select-Object -First 1
    if (-not $driver) {
        Write-Host "No built-in driver found. Install the maker's driver first, then try again." -ForegroundColor Red
        return
    }
    $name = Read-Host "Name for this printer (Enter for 'Printer $ip')"
    if (-not $name) { $name = "Printer $ip" }
    try {
        if ($raw) {
            $portName = "IP_$ip"
            if (-not (Get-PrinterPort -Name $portName -ErrorAction SilentlyContinue)) { Add-PrinterPort -Name $portName -PrinterHostAddress $ip -ErrorAction Stop }
        }
        else {
            $portName = "LPR_$ip"
            if (-not (Get-PrinterPort -Name $portName -ErrorAction SilentlyContinue)) { Add-PrinterPort -Name $portName -LprHostAddress $ip -LprQueueName 'lp' -LprByteCounting -ErrorAction Stop }
        }
        Add-Printer -Name $name -DriverName $driver -PortName $portName -ErrorAction Stop
        Write-Host "Added '$name' using the $driver." -ForegroundColor Green
        Write-Host "If pages come out as gibberish, install the maker's own driver for this model." -ForegroundColor DarkGray
        if ((Read-Host 'Print a test page now? [Y/N]') -match '^[Yy]$') {
            Start-Process rundll32 -ArgumentList 'printui.dll,PrintUIEntry', '/k', '/n', "`"$name`""
        }
    }
    catch {
        Write-Host "Could not add the printer: $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Show-Status {
    $Host.UI.RawUI.WindowTitle = 'Printer status'
    while ($true) {
        Clear-Host
        Write-Host '=== PRINTER STATUS ===' -ForegroundColor Cyan
        Write-SpoolerLine
        $info = @(Get-PrinterInfo)
        Write-Host "`nINSTALLED PRINTERS" -ForegroundColor Yellow
        if ($info) {
            $info | Format-Table @{ l = 'Def'; e = { $_.Default } }, Name, Status, Kind, Port, Address -AutoSize | Out-Host
        }
        else {
            Write-Host 'None installed.'
        }

        Write-Host "FOUND ON YOUR NETWORK (not installed)" -ForegroundColor Yellow
        Write-Host 'Searching your network, a few seconds...' -ForegroundColor DarkGray
        $found = @(Find-NetworkPrinters @($info | ForEach-Object { $_.Address } | Where-Object { $_ }))
        if (-not $found) {
            Write-Host 'Nothing new found. The printer may be off, asleep or on a different network.'
        }
        for ($i = 0; $i -lt $found.Count; $i++) {
            Write-Host ('[{0}] {1}  {2}  (print ports: {3})' -f ($i + 1), $found[$i].Ip, $found[$i].Name, $found[$i].Ports)
        }
        Write-Host ''
        $in = Read-Host 'Type a number to add that printer, R to search again, Q to quit'
        if ($in -match '^[Qq]$') { return }
        if ($in -match '^\d+$' -and [int]$in -ge 1 -and [int]$in -le $found.Count) {
            Invoke-Action 'add' $true $found[[int]$in - 1].Ip
            Read-Host 'Press Enter to search again' | Out-Null
        }
    }
}

# ------------------------------------------------------------
# 4. Ping (-p)
# ------------------------------------------------------------
function Test-OnePrinter($p) {
    Write-Host "`nTesting $($p.Name) at $($p.Address)..." -ForegroundColor Cyan
    $pingOk = Test-Connection -ComputerName $p.Address -Count 3 -Quiet -ErrorAction SilentlyContinue
    $open = @(foreach ($port in 9100, 631, 515) { if (Test-TcpPort $p.Address $port) { $port } })
    if ($pingOk) { Write-Host '  Ping:        replies' -ForegroundColor Green } else { Write-Host '  Ping:        no reply (some printers ignore ping)' -ForegroundColor Yellow }
    if ($open) { Write-Host "  Print ports: open ($($open -join ', '))" -ForegroundColor Green } else { Write-Host '  Print ports: none open' -ForegroundColor Yellow }
    if ($pingOk -or $open) {
        Write-Host '  Result:      WORKS, the printer can be reached.' -ForegroundColor Green
    }
    else {
        Write-Host '  Result:      NOT REACHABLE.' -ForegroundColor Red
        Write-Host '  Check that it is on, on the same network, and that its address has not changed (menu option 3 shows what is on your network, option 11 sets a fixed address).' -ForegroundColor DarkGray
    }
}

function Show-Ping {
    $Host.UI.RawUI.WindowTitle = 'Printer ping'
    while ($true) {
        Clear-Host
        Write-Host '=== PING A PRINTER ===' -ForegroundColor Cyan
        $all = @(Get-PrinterInfo | Where-Object { -not $_.Virtual })
        $list = @($all | Where-Object { $_.Address })
        $noAddr = $all.Count - $list.Count
        if (-not $list) { Write-Host 'No printers with a network address found.'; Read-Host 'Press Enter to close' | Out-Null; return }
        for ($i = 0; $i -lt $list.Count; $i++) { Write-Host ('[{0}] {1}  ({2})' -f ($i + 1), $list[$i].Name, $list[$i].Address) }
        if ($noAddr -gt 0) { Write-Host "($noAddr printer(s) hidden: USB or WSD, no address to ping)" -ForegroundColor DarkGray }
        Write-Host ''
        $in = Read-Host 'Type a number to ping, A for all, Q to quit'
        if ($in -match '^[Qq]$') { return }
        if ($in -match '^[Aa]$') { foreach ($p in $list) { Test-OnePrinter $p } }
        elseif ($in -match '^\d+$' -and [int]$in -ge 1 -and [int]$in -le $list.Count) { Test-OnePrinter $list[[int]$in - 1] }
        else { continue }
        Read-Host "`nPress Enter to go back" | Out-Null
    }
}

# ------------------------------------------------------------
# 5. Broken setups (-b)
# ------------------------------------------------------------
function Add-Check($Status, $Check, $Detail, $Advice = '') {
    $script:counts[$Status]++
    $color = switch ($Status) { 'OK' { 'Green' } 'WARN' { 'Yellow' } 'FAIL' { 'Red' } default { 'Cyan' } }
    Write-Host ('[{0,-4}] ' -f $Status) -NoNewline -ForegroundColor $color
    Write-Host ('{0,-28} {1}' -f $Check, $Detail)
    if ($Advice -and $Status -in 'WARN', 'FAIL') { Write-Host "       -> $Advice" -ForegroundColor DarkGray }
}

function Show-Broken {
    $script:counts = @{ OK = 0; WARN = 0; FAIL = 0; INFO = 0 }
    Write-Host '=== PRINTER CHECK ===' -ForegroundColor Cyan

    $svc = Get-Service -Name Spooler -ErrorAction SilentlyContinue
    if (-not $svc) { Add-Check 'FAIL' 'Print spooler' 'Not found' }
    elseif ("$($svc.StartType)" -eq 'Disabled') { Add-Check 'FAIL' 'Print spooler' 'Disabled' 'Set "Print Spooler" to Automatic in services.msc, then use menu option 2.' }
    elseif ("$($svc.Status)" -ne 'Running') { Add-Check 'FAIL' 'Print spooler' "$($svc.Status)" 'Use menu option 2 to restart it.' }
    else { Add-Check 'OK' 'Print spooler' 'Running' }

    if ($svc -and "$($svc.Status)" -eq 'Running') {
        $info = @(Get-PrinterInfo)
        $real = @($info | Where-Object { -not $_.Virtual })
        if (-not $real) { Add-Check 'INFO' 'Printers' 'None installed (menu option 3 can find some)' }

        $def = $info | Where-Object { $_.Default -eq '*' } | Select-Object -First 1
        if ($def) { Add-Check 'OK' 'Default printer' $def.Name }
        else { Add-Check 'WARN' 'Default printer' 'None set' 'Use menu option 7.' }

        $mode = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows' -ErrorAction SilentlyContinue).LegacyDefaultPrinterMode
        if ($mode -eq 1) { Add-Check 'OK' 'Default printer changes' 'You choose it' }
        else { Add-Check 'WARN' 'Default printer changes' 'Windows switches it to the last printer you used' 'Use menu option 7 and answer Y to stop that.' }

        $drivers = @(Get-PrinterDriver -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
        foreach ($p in $real) {
            $n = if ($p.Name.Length -gt 26) { $p.Name.Substring(0, 26) } else { $p.Name }
            if ($p.Status -eq 'Offline') { Add-Check 'FAIL' $n 'Offline' 'Turn the printer on, then Printer > "Use printer online" in its queue window.' }
            elseif ($p.Status -notmatch $okStatus) { Add-Check 'WARN' $n "Status: $($p.Status)" 'Check the printer for paper, toner, jams or open doors.' }
            else { Add-Check 'OK' $n "Status: $($p.Status)" }

            if ($p.Driver -and $drivers -notcontains $p.Driver) { Add-Check 'FAIL' "$n driver" "'$($p.Driver)' is missing" 'Reinstall the printer driver from the maker.' }
            if ($p.Kind -eq 'WSD') { Add-Check 'WARN' "$n port" 'WSD (breaks when the printer moves)' 'Menu option 11 switches it to a fixed IP address.' }
            if ($p.Name -match '\(Copy \d+\)$') { Add-Check 'WARN' "$n" 'Looks like a duplicate' 'Menu option 9 removes it.' }

            if ($p.Address -and $p.Kind -in 'TCP/IP', 'IPP', 'Shared') {
                $reach = Test-Connection -ComputerName $p.Address -Count 1 -Quiet -ErrorAction SilentlyContinue
                if (-not $reach) { $reach = (Test-TcpPort $p.Address 9100) -or (Test-TcpPort $p.Address 631) -or (Test-TcpPort $p.Address 515) }
                if ($reach) { Add-Check 'OK' "$n reachable" $p.Address }
                else { Add-Check 'FAIL' "$n reachable" "Cannot reach $($p.Address)" 'Is it on? Has its address changed? Use menu options 3 and 4.' }
            }
        }

        $stuck = @(Get-AllJobs | Where-Object { Test-JobStuck $_ })
        if ($stuck) { Add-Check 'WARN' 'Print jobs' "$($stuck.Count) look stuck" 'Menu option 1 cancels one, option 6 clears everything.' }
        else { Add-Check 'OK' 'Print jobs' 'Nothing stuck' }
    }

    Write-Host "`n============================================================" -ForegroundColor Cyan
    Write-Host ('OK: {0}   Warnings: {1}   Problems: {2}' -f $script:counts.OK, $script:counts.WARN, $script:counts.FAIL) -ForegroundColor Cyan
}

# ------------------------------------------------------------
# 6 to 11. Fixes
# ------------------------------------------------------------
function Clear-QueueAction {
    Write-Host 'This cancels EVERY waiting print job, for all users, and restarts the spooler.' -ForegroundColor Yellow
    if ((Read-Host 'Continue? [Y/N]') -notmatch '^[Yy]$') { Write-Host 'Cancelled.'; return }
    try {
        Stop-Service -Name Spooler -Force -ErrorAction Stop
        Remove-Item -Path "$env:SystemRoot\System32\spool\PRINTERS\*" -Force -ErrorAction SilentlyContinue
        Start-Service -Name Spooler -ErrorAction Stop
        Write-Host 'Queue cleared and the spooler is running again.' -ForegroundColor Green
    }
    catch {
        Write-Host "Something went wrong: $($_.Exception.Message)" -ForegroundColor Red
        Start-Service -Name Spooler -ErrorAction SilentlyContinue
    }
}

function Set-DefaultAction {
    $list = @(Get-PrinterInfo)
    if (-not $list) { Write-Host 'No printers installed.'; return }
    $p = Select-FromList $list { param($x) "$($x.Name)$(if ($x.Default -eq '*') { '  (current default)' })" } 'Type the number of the new default printer'
    if (-not $p) { Write-Host 'Cancelled.'; return }
    try {
        (New-Object -ComObject WScript.Network).SetDefaultPrinter($p.Name)
        Write-Host "Default printer is now: $($p.Name)" -ForegroundColor Green
    }
    catch {
        Write-Host "Could not set it: $($_.Exception.Message)" -ForegroundColor Red
        return
    }
    $key = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows'
    if ((Get-ItemProperty $key -ErrorAction SilentlyContinue).LegacyDefaultPrinterMode -ne 1) {
        if ((Read-Host 'Also stop Windows from changing your default automatically? [Y/N]') -match '^[Yy]$') {
            Set-ItemProperty -Path $key -Name LegacyDefaultPrinterMode -Value 1 -Type DWord
            Write-Host 'Done. Windows will leave your default alone.' -ForegroundColor Green
        }
    }
}

function Print-TestPage {
    $list = @(Get-PrinterInfo)
    if (-not $list) { Write-Host 'No printers installed.'; return }
    $p = Select-FromList $list { param($x) $x.Name } 'Type the number of the printer'
    if (-not $p) { Write-Host 'Cancelled.'; return }
    Start-Process rundll32 -ArgumentList 'printui.dll,PrintUIEntry', '/k', '/n', "`"$($p.Name)`""
    Write-Host "Test page sent to $($p.Name)." -ForegroundColor Green
}

function Remove-PrinterAction {
    $list = @(Get-PrinterInfo)
    if (-not $list) { Write-Host 'No printers installed.'; return }
    $p = Select-FromList $list { param($x) "$($x.Name)  ($($x.Kind))" } 'Type the number of the printer to remove'
    if (-not $p) { Write-Host 'Cancelled.'; return }
    if ((Read-Host "Remove '$($p.Name)'? [Y/N]") -notmatch '^[Yy]$') { Write-Host 'Cancelled.'; return }
    try {
        Remove-Printer -Name $p.Name -ErrorAction Stop
        Write-Host 'Removed.' -ForegroundColor Green
    }
    catch {
        Write-Host "Windows said no: $($_.Exception.Message)" -ForegroundColor Red
        if (-not $isAdmin) { Start-Elevated 'remove' }
    }
}

function Remove-DriversAction {
    $used = @(Get-Printer -ErrorAction SilentlyContinue | ForEach-Object { $_.DriverName })
    $old = @(Get-PrinterDriver -ErrorAction SilentlyContinue |
        Where-Object { $used -notcontains $_.Name -and $_.Name -notmatch '^(Microsoft|Remote Desktop|Generic|Send To OneNote|WSD)' })
    if (-not $old) { Write-Host 'No unused printer drivers found.' -ForegroundColor Green; return }
    for ($i = 0; $i -lt $old.Count; $i++) { Write-Host ('[{0}] {1}  ({2})' -f ($i + 1), $old[$i].Name, $old[$i].PrinterEnvironment) }
    $in = Read-Host 'Numbers to remove, separated by commas, A for all, Enter to cancel'
    if (-not $in) { Write-Host 'Cancelled.'; return }
    $pick = if ($in -match '^[Aa]$') { $old } else {
        @($in -split '[,\s]+' | Where-Object { $_ -match '^\d+$' -and [int]$_ -ge 1 -and [int]$_ -le $old.Count } | ForEach-Object { $old[[int]$_ - 1] })
    }
    foreach ($d in $pick) {
        try {
            Remove-PrinterDriver -Name $d.Name -PrinterEnvironment $d.PrinterEnvironment -ErrorAction Stop
            Write-Host "Removed: $($d.Name)" -ForegroundColor Green
        }
        catch {
            Write-Host "Could not remove $($d.Name): $($_.Exception.Message)" -ForegroundColor Yellow
            Write-Host '  (If it is in use, restart the spooler with menu option 2 and try again.)' -ForegroundColor DarkGray
        }
    }
    Write-Host 'This removes drivers from the print system, not from the Windows driver store.' -ForegroundColor DarkGray
}

function Switch-WsdAction {
    $list = @(Get-PrinterInfo | Where-Object { $_.Kind -eq 'WSD' })
    if (-not $list) { Write-Host 'No WSD printers found.' -ForegroundColor Green; return }
    $p = Select-FromList $list { param($x) $x.Name } 'Type the number of the printer to switch'
    if (-not $p) { Write-Host 'Cancelled.'; return }
    $ip = Read-Host "IP address of '$($p.Name)' (printer screen, router page, or menu option 3)"
    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($ip, [ref]$parsed) -or $parsed.AddressFamily -ne 'InterNetwork') {
        Write-Host 'That is not an IPv4 address.' -ForegroundColor Red
        return
    }
    if (-not ((Test-Connection -ComputerName $ip -Count 2 -Quiet -ErrorAction SilentlyContinue) -or (Test-TcpPort $ip 9100))) {
        if ((Read-Host 'That address does not answer. Continue anyway? [Y/N]') -notmatch '^[Yy]$') { Write-Host 'Cancelled.'; return }
    }
    $portName = "IP_$ip"
    try {
        if (-not (Get-PrinterPort -Name $portName -ErrorAction SilentlyContinue)) { Add-PrinterPort -Name $portName -PrinterHostAddress $ip -ErrorAction Stop }
        Set-Printer -Name $p.Name -PortName $portName -ErrorAction Stop
        Write-Host "'$($p.Name)' now uses the fixed address $ip." -ForegroundColor Green
        Write-Host 'Tip: reserve this address for the printer in your router so it never changes.' -ForegroundColor DarkGray
    }
    catch {
        Write-Host "Could not switch it: $($_.Exception.Message)" -ForegroundColor Red
    }
}

# ------------------------------------------------------------
# Dispatch
# ------------------------------------------------------------
function Invoke-Action($name, [bool]$fromWindow = $false, $ip = $null) {
    if ($name -in $needsAdmin -and -not $isAdmin) { Start-Elevated $name $ip; return }
    if ($name -in $ownWindow -and -not $fromWindow) { Open-Window $name; return }
    switch ($name) {
        'queue' { Show-Queue }
        'restart' { Restart-SpoolerAction }
        'status' { Show-Status }
        'ping' { Show-Ping }
        'broken' { Show-Broken }
        'clear' { Clear-QueueAction }
        'default' { Set-DefaultAction }
        'test' { Print-TestPage }
        'remove' { Remove-PrinterAction }
        'drivers' { Remove-DriversAction }
        'wsd' { Switch-WsdAction }
        'add' { Add-NetworkPrinter $ip }
    }
}

if ($windowAction) {
    $Host.UI.RawUI.WindowTitle = "Printer: $windowAction"
    Invoke-Action $windowAction $true $script:ipArg
    if ($windowAction -notin $ownWindow) { Read-Host "`nPress Enter to close" | Out-Null }
    return
}

if ($switchAction) { Invoke-Action $switchAction; return }

$menu = @(
    @('queue', 'See the queue and cancel a job', 'printer -v'),
    @('restart', 'Restart the spooler (then open the queue)', 'printer -r'),
    @('status', 'Printer status, and find printers to add', 'printer -s'),
    @('ping', 'Ping a printer', 'printer -p'),
    @('broken', 'Find broken setups', 'printer -b'),
    @('clear', 'Clear the whole queue (stuck jobs)', ''),
    @('default', 'Set the default printer', ''),
    @('test', 'Print a test page', ''),
    @('remove', 'Remove a printer (ghosts, duplicates)', ''),
    @('drivers', 'Remove unused printer drivers', ''),
    @('wsd', 'Switch a WSD printer to a fixed IP address', '')
)

while ($true) {
    Write-Host "`n=== PRINTER HELPER ===" -ForegroundColor Cyan
    Write-SpoolerLine
    for ($i = 0; $i -lt $menu.Count; $i++) {
        $hint = if ($menu[$i][2]) { "   ($($menu[$i][2]))" } else { '' }
        Write-Host ('{0,2}  {1}{2}' -f ($i + 1), $menu[$i][1], $hint)
    }
    Write-Host ' Q  Quit'
    $in = Read-Host 'Type a number'
    if ($in -match '^[Qq]$' -or [string]::IsNullOrWhiteSpace($in)) { return }
    if ($in -match '^\d+$' -and [int]$in -ge 1 -and [int]$in -le $menu.Count) {
        Invoke-Action $menu[[int]$in - 1][0]
    }
    else {
        Write-Host "Choose 1 to $($menu.Count), or Q." -ForegroundColor Yellow
    }
}