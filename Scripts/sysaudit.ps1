<#
.SYNOPSIS
    Security check: antivirus, firewall, updates, encryption and more. Type 'sysaudit -h'.
.CATEGORY
    Monitoring
#>

# ---- Options ----
$AuditVersion = '0.5'
$deep = $false
$outFile = $null
$wantOut = $false
$help = $false
$showVersion = $false

foreach ($a in $args) {
    $t = [string]$a
    if ($wantOut) { $outFile = $t; $wantOut = $false; continue }
    if ($t -match '^--?[hovw]+$') {
        if ($t -match 'h') { $help = $true }
        if ($t -match 'v') { $showVersion = $true }
        if ($t -match 'w') { $deep = $true }
        if ($t -match 'o') { $wantOut = $true }
        continue
    }
    Write-Host "Unknown option: $t (try sysaudit -h)" -ForegroundColor Red
    return
}
if ($wantOut) { Write-Host "-o needs a file name, e.g. -o audit.csv" -ForegroundColor Red; return }

if ($help) {
    Write-Host @'

SYSAUDIT: quick security check of this PC

  sysaudit                    Run all checks
  sysaudit -w                 Also ask Windows Update about waiting updates (slow, needs internet)
  sysaudit -o audit.csv       Save the results to a CSV file
  sysaudit -o Downloads\a.csv Save to Downloads (Desktop and Documents work too)
  sysaudit -v                 Show the sysaudit version
  sysaudit -h                 Show this help

Options can be combined, e.g. -wo audit.csv
Some checks need an administrator terminal. Without it they are skipped, not hidden.
'@
    return
}

if ($showVersion) {
    Write-Host "sysaudit version $AuditVersion"
    return
}

# ---- Setup ----
$isAdmin = [Security.Principal.WindowsPrincipal]::new(
    [Security.Principal.WindowsIdentity]::GetCurrent()
).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$toolkitVersion = 'unknown'
$vf = Join-Path $PSScriptRoot 'version.txt'
if (Test-Path $vf) { $toolkitVersion = (Get-Content $vf -Raw).Trim() }

$results = [System.Collections.Generic.List[object]]::new()
$script:lastCat = $null

function Add-Result($Cat, $Check, $Status, $Detail, $Advice = '') {
    if ($script:lastCat -ne $Cat) {
        Write-Host "`n--- $Cat ---" -ForegroundColor DarkYellow
        $script:lastCat = $Cat
    }
    $color = switch ($Status) { 'OK' { 'Green' } 'WARN' { 'Yellow' } 'FAIL' { 'Red' } 'SKIP' { 'DarkGray' } default { 'Cyan' } }
    Write-Host ("[{0,-4}] " -f $Status) -NoNewline -ForegroundColor $color
    Write-Host ("{0,-24} {1}" -f $Check, $Detail)
    if ($Advice -and $Status -in 'WARN', 'FAIL') { Write-Host "       -> $Advice" -ForegroundColor DarkGray }
    $results.Add([PSCustomObject]@{ AuditVersion = $AuditVersion; Category = $Cat; Check = $Check; Status = $Status; Detail = $Detail; Advice = $Advice })
}

function Skip-Admin($Cat, $Check) {
    Add-Result $Cat $Check 'SKIP' 'Skipped (needs an administrator terminal)'
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "                SYSTEM SECURITY AUDIT                       " -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Audit v$AuditVersion  |  Toolkit v$toolkitVersion" -ForegroundColor DarkGray
if (-not $isAdmin) { Write-Host "(Not running as administrator: a few checks will be skipped)" -ForegroundColor DarkGray }

# ---- Antivirus ----
$c = 'Antivirus'
try {
    $mp = Get-MpComputerStatus -ErrorAction Stop
    if ($mp.RealTimeProtectionEnabled) {
        Add-Result $c 'Real-time protection' 'OK' 'Enabled'
    } else {
        Add-Result $c 'Real-time protection' 'FAIL' 'Disabled' 'Turn it on in Windows Security > Virus & threat protection.'
    }
    $age = [int]((Get-Date) - $mp.AntivirusSignatureLastUpdated).TotalDays
    $st = if ($age -le 3) { 'OK' } elseif ($age -le 7) { 'WARN' } else { 'FAIL' }
    Add-Result $c 'Virus definitions' $st "Updated $age day(s) ago (v$($mp.AntivirusSignatureVersion))" 'Open Windows Security > Virus & threat protection > Check for updates.'
} catch {
    Add-Result $c 'Windows Defender' 'INFO' 'Status not available (another antivirus may be in charge)'
}
try {
    $names = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop |
        ForEach-Object { $_.displayName })
    if ($names) { Add-Result $c 'Registered antivirus' 'INFO' ($names -join ', ') }
} catch { }

# ---- Firewall ----
$c = 'Windows Firewall'
$profiles = @(Get-NetFirewallProfile -ErrorAction SilentlyContinue)
if (-not $profiles) { Add-Result $c 'Firewall' 'INFO' 'Status not available' }
foreach ($p in $profiles) {
    if ($p.Enabled) { Add-Result $c "$($p.Name) profile" 'OK' 'Active' }
    else { Add-Result $c "$($p.Name) profile" 'FAIL' 'Disabled' 'Turn it on in Windows Security > Firewall & network protection.' }
}

# ---- Updates ----
$c = 'Windows Updates'
try {
    $last = Get-HotFix -ErrorAction Stop | Where-Object InstalledOn | Sort-Object InstalledOn -Descending | Select-Object -First 1
    if ($last) {
        $days = [int]((Get-Date) - $last.InstalledOn).TotalDays
        $st = if ($days -le 45) { 'OK' } elseif ($days -le 90) { 'WARN' } else { 'FAIL' }
        Add-Result $c 'Last update installed' $st "$days day(s) ago ($($last.HotFixID))" 'Open Settings > Windows Update and check for updates.'
    } else {
        Add-Result $c 'Last update installed' 'INFO' 'No update history found'
    }
} catch {
    Add-Result $c 'Last update installed' 'INFO' 'Could not read update history'
}
$restart = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
           (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
if ($restart) { Add-Result $c 'Restart pending' 'WARN' 'A restart is waiting' 'Restart this PC to finish installing updates.' }
else { Add-Result $c 'Restart pending' 'OK' 'No restart waiting' }
if ($deep) {
    Write-Host "  (asking Windows Update, this can take a minute...)" -ForegroundColor DarkGray
    try {
        $found = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher().Search("IsInstalled=0 and IsHidden=0")
        $n = $found.Updates.Count
        if ($n -eq 0) { Add-Result $c 'Waiting updates' 'OK' 'None' }
        else { Add-Result $c 'Waiting updates' 'WARN' "$n waiting" 'Open Settings > Windows Update and install them.' }
    } catch {
        Add-Result $c 'Waiting updates' 'SKIP' 'Could not reach Windows Update'
    }
}

# ---- Encryption ----
$c = 'Encryption'
if (-not (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue)) {
    Add-Result $c 'BitLocker' 'INFO' 'Not available on this edition of Windows'
} elseif (-not $isAdmin) {
    Skip-Admin $c 'BitLocker'
} else {
    try {
        foreach ($v in Get-BitLockerVolume -ErrorAction Stop) {
            $name = "Drive $($v.MountPoint)"
            if ("$($v.VolumeStatus)" -eq 'FullyEncrypted') {
                if ("$($v.ProtectionStatus)" -eq 'On') { Add-Result $c $name 'OK' 'Encrypted, protection on' }
                else { Add-Result $c $name 'WARN' 'Encrypted, but protection is suspended' 'Resume protection under Manage BitLocker in Control Panel.' }
            } elseif ("$($v.VolumeStatus)" -like '*InProgress') {
                Add-Result $c $name 'INFO' "$($v.VolumeStatus) ($($v.EncryptionPercentage)%)"
            } else {
                Add-Result $c $name 'WARN' "Not encrypted ($($v.VolumeStatus))" 'Consider turning on BitLocker, especially on a laptop.'
            }
        }
    } catch {
        Add-Result $c 'BitLocker' 'INFO' 'Could not read BitLocker status'
    }
}

# ---- Startup protection ----
$c = 'Startup Protection'
if (-not $isAdmin) {
    Skip-Admin $c 'Secure Boot'
    Skip-Admin $c 'TPM'
} else {
    try {
        if (Confirm-SecureBootUEFI -ErrorAction Stop) { Add-Result $c 'Secure Boot' 'OK' 'On' }
        else { Add-Result $c 'Secure Boot' 'WARN' 'Off' 'Turn it on in your PC firmware (BIOS/UEFI) settings.' }
    } catch {
        Add-Result $c 'Secure Boot' 'INFO' 'Not supported (older BIOS-style startup)'
    }
    try {
        $tpm = Get-Tpm -ErrorAction Stop
        if ($tpm.TpmReady) { Add-Result $c 'TPM' 'OK' 'Present and ready' }
        elseif ($tpm.TpmPresent) { Add-Result $c 'TPM' 'WARN' 'Present but not ready' 'Check TPM settings in Windows Security > Device security.' }
        else { Add-Result $c 'TPM' 'WARN' 'Not found' 'Some security features need a TPM. Check your firmware settings.' }
    } catch {
        Add-Result $c 'TPM' 'INFO' 'Could not read TPM status'
    }
}
$sac = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction SilentlyContinue).VerifiedAndReputablePolicyState
$sacText = switch ($sac) { 0 { 'Off' } 1 { 'On (blocks unsigned downloaded apps and scripts)' } 2 { 'Evaluation mode' } default { 'Not available on this Windows' } }
Add-Result $c 'Smart App Control' 'INFO' $sacText

# ---- Accounts and access ----
$c = 'Accounts and Access'
$uacKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
$uac = Get-ItemProperty $uacKey -ErrorAction SilentlyContinue
if ($uac.EnableLUA -ne 1) {
    Add-Result $c 'UAC' 'FAIL' 'Disabled (high risk)' 'Turn it on in Control Panel > Change User Account Control settings, then restart.'
} elseif ($uac.ConsentPromptBehaviorAdmin -eq 0) {
    Add-Result $c 'UAC' 'FAIL' 'On, but admins are never asked' 'Raise the UAC slider in Control Panel > Change User Account Control settings.'
} else {
    Add-Result $c 'UAC' 'OK' 'Enabled'
}

$sudoCmd = Get-Command sudo.exe -ErrorAction SilentlyContinue
$sudoPolicy = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Sudo' -ErrorAction SilentlyContinue).EnableSudo
if (-not $sudoCmd) {
    Add-Result $c 'Windows sudo' 'INFO' 'Not available on this Windows (needs Windows 11 24H2 or newer)'
}
elseif ($sudoPolicy -eq 0) {
    Add-Result $c 'Windows sudo' 'OK' 'Disabled by policy'
}
else {
    $mode = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\Sudo' -ErrorAction SilentlyContinue).Enabled
    switch ($mode) {
        1 { Add-Result $c 'Windows sudo' 'INFO' 'On (new window mode)' }
        2 { Add-Result $c 'Windows sudo' 'WARN' 'On (input closed mode)' "Turn it off with 'off sudo' if you don't use it." }
        3 { Add-Result $c 'Windows sudo' 'WARN' 'On (inline mode, the riskiest)' "Use new window mode, or turn it off with 'off sudo'." }
        default { Add-Result $c 'Windows sudo' 'OK' 'Off' }
    }
}

$rdp = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -ErrorAction SilentlyContinue).fDenyTSConnections
if ($rdp -eq 0) {
    $nla = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -ErrorAction SilentlyContinue).UserAuthentication
    if ($nla -eq 0) { Add-Result $c 'Remote Desktop' 'FAIL' 'On, without network-level authentication' 'Turn on NLA in Settings > System > Remote Desktop.' }
    else { Add-Result $c 'Remote Desktop' 'WARN' 'On' 'Turn it off in Settings > System > Remote Desktop if you do not use it.' }
} elseif ($rdp -eq 1) {
    Add-Result $c 'Remote Desktop' 'OK' 'Off'
}

if ($isAdmin) {
    try {
        if ((Get-SmbServerConfiguration -ErrorAction Stop).EnableSMB1Protocol) {
            Add-Result $c 'Old file sharing (SMB1)' 'FAIL' 'On' 'Turn off "SMB 1.0/CIFS" under Windows Features.'
        } else {
            Add-Result $c 'Old file sharing (SMB1)' 'OK' 'Off'
        }
    } catch { Add-Result $c 'Old file sharing (SMB1)' 'INFO' 'Could not read' }
} else {
    Skip-Admin $c 'Old file sharing (SMB1)'
}

try {
    $guest = Get-LocalUser -Name 'Guest' -ErrorAction Stop
    if ($guest.Enabled) { Add-Result $c 'Guest account' 'WARN' 'Enabled' 'Disable it in Computer Management > Local Users and Groups.' }
    else { Add-Result $c 'Guest account' 'OK' 'Disabled' }
} catch { }

$winlogon = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction SilentlyContinue
if ($winlogon.PSObject.Properties['DefaultPassword']) {
    Add-Result $c 'Automatic sign-in' 'FAIL' 'A password is stored in plain text' 'Turn off automatic sign-in (run netplwiz) and clear the stored password.'
} elseif ("$($winlogon.AutoAdminLogon)" -eq '1') {
    Add-Result $c 'Automatic sign-in' 'WARN' 'On' 'Anyone starting this PC gets in. Turn it off if the PC is shared or portable.'
} else {
    Add-Result $c 'Automatic sign-in' 'OK' 'Off'
}

# ---- Summary ----
$count = { param($s) @($results | Where-Object Status -eq $s).Count }
$skipped = & $count 'SKIP'
Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host ("OK: {0}   Warnings: {1}   Problems: {2}   Skipped: {3}" -f (& $count 'OK'), (& $count 'WARN'), (& $count 'FAIL'), $skipped) -ForegroundColor Cyan
if ($skipped -gt 0) { Write-Host "Run in an administrator terminal to include the $skipped skipped check(s)." -ForegroundColor DarkGray }
if (-not $deep) { Write-Host "Add -w to also check Windows Update for waiting updates." -ForegroundColor DarkGray }

# ---- Save ----
if ($outFile) {
    if ($outFile -notmatch '\.csv$') { $outFile += '.csv' }
    $places = @{
        downloads = Join-Path $env:USERPROFILE 'Downloads'
        desktop   = [Environment]::GetFolderPath('Desktop')
        documents = [Environment]::GetFolderPath('MyDocuments')
    }
    $first, $rest = $outFile -split '[\\/]', 2
    if ($rest -and $places.ContainsKey($first.ToLower())) { $outFile = Join-Path $places[$first.ToLower()] $rest }
    elseif ($outFile -notmatch '[\\/]') { $outFile = Join-Path $places['desktop'] $outFile }
    try {
        $results | Export-Csv -LiteralPath $outFile -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
        Write-Host "Saved to $outFile" -ForegroundColor Green
    } catch {
        Write-Warning "Could not save the CSV: $($_.Exception.Message)"
    }
}