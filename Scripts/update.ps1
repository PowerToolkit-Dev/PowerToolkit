<#
.SYNOPSIS
    Update the toolkit from GitHub (runs only when you type 'update').
.CATEGORY
    Maintenance
.DESCRIPTION
    update           update to the latest version
    update -0.5      update only up to version 0.5 (includes everything before it)
    update -Check    show what is new since your version
    update -Revert   undo the last update (same terminal window only)
#>
param(
    [Parameter(Position = 0)][string]$Version,
    [switch]$Check,
    [switch]$Revert,
    [Alias('y')][switch]$Yes,
    [Alias('v')][switch]$Installed,
    [Alias('h')][switch]$Help
)

if ($Help) {
    Write-Host @'

UPDATE: keep the toolkit current

  update           Update to the latest version (asks first)
  update -0.5      Update only up to version 0.5, including everything before it
  update -Check    Show what is new, without installing
  update -Revert   Undo the last update (same terminal window only)
  update -y        Skip the questions and install everything ticked by default
  update -v        Show the installed version
  update -h        Show this help
'@
    return
}

$Owner = 'PowerToolkit-Dev'
$Repo = 'PowerToolkit'
$Branch = 'main'

# Use the installed copy found on PATH, otherwise this script's own folder
$onPath = $env:Path -split ';' | Where-Object {
    $_ -and [IO.File]::Exists("$_\version.txt") -and [IO.File]::Exists("$_\update.ps1")
} | Select-Object -First 1
$InstallDir = if ($onPath) { $onPath.TrimEnd('\') } else { $PSScriptRoot }
$VersionFile = Join-Path $InstallDir 'version.txt'
$Headers = @{ 'User-Agent' = 'PowerToolkit-Updater' }
$Raw = "https://raw.githubusercontent.com/$Owner/$Repo"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function ConvertTo-Ver([string]$text) {
    try {
        $v = [version]($text.Trim().TrimStart('-', 'v'))
        $three = [version]::new($v.Major, $v.Minor, [math]::Max($v.Build, 0))
        if ($v.Revision -gt 0) { $v } else { $three }
    }
    catch { $null }
}

function Get-Text($url) {
    [string](Invoke-WebRequest -Uri $url -Headers $Headers -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop).Content
}

# Turns a "## 0.5" style file into one object per line, tagged with its version
function Read-Sections([string]$text) {
    $v = $null
        foreach ($line in $text.TrimStart([char]0xFEFF) -split "`r?`n") {
        if ($line -match '^\s*(?:#+\s*)?\[?(?:v|version\s*)?(\d+(?:\.\d+){1,3})(?![\w.])') {
            $v = ConvertTo-Ver $Matches[1]
        }
        elseif ($v -and $line.Trim()) {
            [PSCustomObject]@{ Version = $v; Line = $line.TrimEnd() }
        }
    }
}

# Script names only, so a sentence is never mistaken for a script
function Get-Names($line) {
    foreach ($part in $line -split ',') {
        if ($part -match '^\s*(?:[-*+]\s+)?`?([\w-]+)(?:\.ps1)?`?\s*(?:$|->|=>|:|\(|-\s|replaced\b)') {
            "$($Matches[1]).ps1"
        }
    }
}

function Test-Differs($a, $b) {
    ((Get-Content -LiteralPath $a) -join "`n") -cne ((Get-Content -LiteralPath $b) -join "`n")
}
# Reads a line like "# Requires: filescan, cmdlog" from the top of a script
function Get-Requires($path) {
    foreach ($line in Get-Content -LiteralPath $path -TotalCount 40) {
        if ($line -match '^\s*#\s*Requires:\s*(.+)$') {
            return @($Matches[1] -split '[,\s]+' | Where-Object { $_ } |
                ForEach-Object { "$($_ -replace '\.ps1$','').ps1" })
        }
    }
    @()
}

# Window with check boxes. Returns the ticked items, or $null if cancelled
function Select-Scripts($items) {
    Add-Type -AssemblyName System.Windows.Forms
    $form = [System.Windows.Forms.Form]@{
        Text = 'Choose scripts to install'; Width = 420; Height = 500
        TopMost = $true; StartPosition = 'CenterScreen'
    }
    $list = [System.Windows.Forms.CheckedListBox]@{ Dock = 'Fill'; CheckOnClick = $true }
    foreach ($item in $items) { [void]$list.Items.Add($item.Label, $item.Checked) }
    $ok = [System.Windows.Forms.Button]@{ Text = 'Install'; Dock = 'Bottom'; DialogResult = 'OK' }
    $no = [System.Windows.Forms.Button]@{ Text = 'Cancel'; Dock = 'Bottom'; DialogResult = 'Cancel' }
    $form.Controls.AddRange(@($list, $ok, $no))
    $form.AcceptButton = $ok
    $form.CancelButton = $no
    $answer = $form.ShowDialog()
    $picked = @(foreach ($i in $list.CheckedIndices) { $items[$i] })
    $form.Dispose()
    if ($answer -eq 'OK') { , $picked }
}

if ($Installed) {
    $file = Join-Path $InstallDir 'version.txt'
    if (Test-Path $file) {
        Write-Host "Power Toolkit version $((Get-Content $file -Raw).Trim())"
    }
    else {
        Write-Host "Version unknown: no version.txt found." -ForegroundColor Yellow
    }
    return
}

# ---- Revert ----
if ($Revert) {
    $undo = $global:ToolkitRollback
    if (-not $undo) {
        Write-Host "Nothing to revert. This only works in the window where you updated." -ForegroundColor Yellow
        return
    }
    try {
        Get-ChildItem -LiteralPath $undo.Backup -Filter '*.ps1' -File -ErrorAction Stop |
        ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination $InstallDir -Force -ErrorAction Stop
            Write-Host "  Restored: $($_.BaseName)"
        }
        foreach ($path in $undo.Added) {
            if (Test-Path -LiteralPath $path) {
                Remove-Item -LiteralPath $path -Force -ErrorAction Stop
                Write-Host "  Removed: $(Split-Path $path -Leaf)"
            }
        }
        Set-Content -Path $VersionFile -Value $undo.Version -Encoding ASCII -ErrorAction Stop
        $global:ToolkitRollback = $null
        Write-Host "Reverted to version $($undo.Version)." -ForegroundColor Green
    }
    catch {
        Write-Host "Revert failed: $($_.Exception.Message)" -ForegroundColor Red
    }
    return
}

$tmp = Join-Path $env:TEMP ("PowerToolkit-update-" + [guid]::NewGuid().ToString('N'))
$zip = "$tmp.zip"

try {
    # ---- Compare versions ----
    $local = if (Test-Path $VersionFile) { ConvertTo-Ver (Get-Content $VersionFile -Raw) }
    if (-not $local) { $local = [version]'0.0.0' }

    Write-Host "Checking GitHub for updates..." -ForegroundColor Cyan
    $latest = ConvertTo-Ver (Get-Text "$Raw/$Branch/version.txt")
    if (-not $latest) { throw "version.txt on GitHub is not a version number." }
    Write-Host "Installed: $local   |   Latest: $latest"

    $target = $latest
    if ($Version) {
        $target = ConvertTo-Ver $Version
        if (-not $target) { Write-Host "Not a version number: $Version" -ForegroundColor Red; return }
        if ($target -gt $latest) { Write-Host "Version $target does not exist yet." -ForegroundColor Red; return }
        if ($target -lt $local) { Write-Host "You are already past $target." -ForegroundColor Yellow; return }
    }
    elseif ($latest -le $local) {
        Write-Host "You're up to date." -ForegroundColor Green
        return
    }

    # ---- Show what is new ----
    $notes = @(Read-Sections (Get-Text "$Raw/$Branch/CHANGELOG.md"))
    $added = @(Read-Sections (Get-Text "$Raw/$Branch/added.txt"))
    $dropped = @(Read-Sections (Get-Text "$Raw/$Branch/dropped.txt"))

    $newVersions = @($notes + $added + $dropped |
        Where-Object { $_.Version -gt $local -and $_.Version -le $target } |
        ForEach-Object { $_.Version } | Sort-Object -Unique)

    foreach ($v in $newVersions) {
        Write-Host "`n== $v ==" -ForegroundColor Yellow
        $notes   | Where-Object Version -eq $v | ForEach-Object { Write-Host $_.Line }
        $added   | Where-Object Version -eq $v | ForEach-Object { Write-Host "  Added:   $($_.Line.TrimStart(' ','-','*'))" -ForegroundColor Green }
        $dropped | Where-Object Version -eq $v | ForEach-Object { Write-Host "  Dropped: $($_.Line.TrimStart(' ','-','*'))" -ForegroundColor Red }
    }
    if ($Check) { return }

        if (-not $Yes -and (Read-Host "`nUpdate to version $target? [Y/N]") -notmatch '^[Yy]$') {
        Write-Host "Cancelled. Nothing was changed."
        return
    }

    # ---- Find and download that version ----
    $ref = "refs/heads/$Branch"
    if ($target -lt $latest) {
        $ref = $null
        $commits = Invoke-RestMethod -Uri "https://api.github.com/repos/$Owner/$Repo/commits?path=version.txt&sha=$Branch&per_page=100" -Headers $Headers -ErrorAction Stop
        foreach ($commit in $commits) {
            if ((ConvertTo-Ver (Get-Text "$Raw/$($commit.sha)/version.txt")) -eq $target) { $ref = $commit.sha; break }
        }
        if (-not $ref) { throw "No copy of version $target was found on GitHub." }
    }

    Write-Host "Downloading..." -ForegroundColor Cyan
    Invoke-WebRequest -Uri "https://github.com/$Owner/$Repo/archive/$ref.zip" -Headers $Headers -UseBasicParsing -OutFile $zip -ErrorAction Stop
    Expand-Archive -Path $zip -DestinationPath $tmp -Force
    $root = (Get-ChildItem -Path $tmp -Directory | Select-Object -First 1).FullName
    $src = Join-Path $root 'Scripts'
    if (-not (Test-Path $src)) { throw "That download has no Scripts folder." }

    # ---- Work out which scripts are dropped ----
    $gone = @{}
    $history = @($added | ForEach-Object { [PSCustomObject]@{ Version = $_.Version; Line = $_.Line; Drop = $false } }) +
    @($dropped | ForEach-Object { [PSCustomObject]@{ Version = $_.Version; Line = $_.Line; Drop = $true } })
    foreach ($entry in $history | Where-Object Version -le $target | Sort-Object Version, Drop) {
        foreach ($name in Get-Names $entry.Line) {
            if ($entry.Drop) { $gone[$name] = $true } else { $gone.Remove($name) }
        }
    }
    $gone.Remove('update.ps1')

    $recent = @($added | Where-Object { $_.Version -gt $local -and $_.Version -le $target } |
        ForEach-Object { Get-Names $_.Line })

    # ---- Let the user tick what they want ----
    $files = @(Get-ChildItem -Path $src -Filter '*.ps1' -File)
    $uninstaller = Join-Path $root 'Uninstall.ps1'
    if (Test-Path $uninstaller) { $files += Get-Item $uninstaller }

    $choices = @(foreach ($file in $files | Sort-Object Name) {
            if ($file.Name -eq 'update.ps1' -or $gone.ContainsKey($file.Name)) { continue }
            $dest = Join-Path $InstallDir $file.Name
            $exists = Test-Path $dest
            if ($exists -and -not (Test-Differs $dest $file.FullName)) { continue }
            $tag = if ($exists) { 'update' } else { 'new' }
            [PSCustomObject]@{
                Label   = "$($file.BaseName)  ($tag)" + $(if ($needs = Get-Requires $file.FullName) { "  - needs " + (($needs -replace '\.ps1$','') -join ', ') })
                File    = $file
                Checked = [bool]($exists -or $recent -contains $file.Name)
            }
        })

    $selected = @($choices)
    if ($choices.Count -and -not $Yes) {
        $selected = Select-Scripts $choices
        if ($null -eq $selected) { Write-Host "Cancelled. Nothing was changed."; return }
    }
    elseif ($Yes) {
        $selected = @($choices | Where-Object Checked)
    }

    # Pull in anything the chosen scripts need
    $byName = @{}
    foreach ($c in $choices) { $byName[$c.File.Name] = $c }
    $chosen = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]@($selected | ForEach-Object { $_.File.Name }), [StringComparer]::OrdinalIgnoreCase)
    do {
        $grew = $false
        foreach ($name in @($chosen)) {
            foreach ($req in Get-Requires $byName[$name].File.FullName) {
                if ($byName.ContainsKey($req)) {
                    if ($chosen.Add($req)) { Write-Host "  Also installing $req (needed by $name)" -ForegroundColor Cyan; $grew = $true }
                }
                elseif (-not (Test-Path (Join-Path $InstallDir $req))) {
                    Write-Warning "$name needs $req, which is not installed and is not in this release."
                }
            }
        }
    } while ($grew)

    $install = @($chosen | ForEach-Object { $byName[$_].File })
    # The updater itself only moves forward, and goes last
    $self = Join-Path $src 'update.ps1'
    if ($target -eq $latest -and (Test-Path $self)) { $install += Get-Item $self }

    # ---- Back up, install, remove ----
    $backup = Join-Path $InstallDir ("backup\v{0}-{1}" -f $local, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $backup -Force | Out-Null
    $global:ToolkitRollback = @{ Backup = $backup; Version = "$local"; Added = @() }

    foreach ($file in $install) {
        $dest = Join-Path $InstallDir $file.Name
        if (Test-Path $dest) { Copy-Item -LiteralPath $dest -Destination $backup -Force -ErrorAction Stop }
        else { $global:ToolkitRollback.Added += $dest }
        Copy-Item -LiteralPath $file.FullName -Destination $dest -Force -ErrorAction Stop
        Unblock-File -LiteralPath $dest -ErrorAction SilentlyContinue
    }

    foreach ($name in $gone.Keys) {
        $old = Join-Path $InstallDir $name
        if (-not (Test-Path $old)) { continue }
        Copy-Item -LiteralPath $old -Destination $backup -Force -ErrorAction Stop
        Remove-Item -LiteralPath $old -Force
        Write-Host "  Removed: $name" -ForegroundColor Red
    }

    Set-Content -Path $VersionFile -Value "$target" -Encoding ASCII
    $package = Join-Path $InstallDir 'package'
    if (Test-Path $package) {
        foreach ($f in 'install.ps1', 'Uninstall.ps1', 'Install-Toolkit.bat', 'Uninstall-Toolkit.bat', 'version.txt') {
            $p = Join-Path $root $f
            if (Test-Path $p) { Copy-Item -LiteralPath $p -Destination $package -Force }
        }
    }

    # ---- Make sure the toolkit folder is on PATH ----
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $folders = $userPath -split ';' | ForEach-Object { $_.TrimEnd('\') }
    if ($folders -notcontains $InstallDir.TrimEnd('\')) {
        [Environment]::SetEnvironmentVariable('Path', "$userPath;$InstallDir".Trim(';'), 'User')
        $env:Path += ";$InstallDir"
    }

    Write-Host "`nNow on version $target. Installed $($install.Count) script(s)." -ForegroundColor Green
    Write-Host "To undo, run 'update -Revert' before closing this window." -ForegroundColor Yellow
}
catch {
    Write-Host "Update failed: $($_.Exception.Message)" -ForegroundColor Red
}
finally {
    Remove-Item -Path $tmp, $zip -Recurse -Force -ErrorAction SilentlyContinue
}