<#
.SYNOPSIS
    File search by name and age in days. Run "filescan -h" for switches and examples.
.CATEGORY
    File Search
#>

$numbers = [System.Collections.Generic.List[double]]::new()
$Pattern = "*"
$allDrives = $false
$includeSystem = $false
$useAccessed = $false
$compare = $false
$help = $false
$pick = $null
$pickFolder = $false
$outFile = $null
$wantOutput = $false
$picks = [System.Collections.Generic.List[int]]::new()
$rangeOpen = $false
$delete = $false
$findDupes = $false
$sortSize = $false
$folder = $null

# ------------------------------------------------------------
# 1. Parse Arguments & Switches
# ------------------------------------------------------------
foreach ($item in $args) {
    $text = [string]$item
    # The argument right after -o is the CSV file name
    if ($wantOutput) { $outFile = $text; $wantOutput = $false; continue }

    # Result numbers: !3, [3], !1-6, !1 - !6
    if ($text -eq "-" -and $picks.Count -gt 0) { $rangeOpen = $true; continue }
    if ($text -match '^(?:!(\d{1,7})(?:-!?(\d{1,7}))?|\[(\d{1,7})\])(.*)$') {
        $first = [int]("$($Matches[1])$($Matches[3])")
        $last = if ($Matches[2]) { [int]$Matches[2] } else { $first }
        $text = $Matches[4]
        if ($rangeOpen) { $first = $picks[$picks.Count - 1]; $rangeOpen = $false }
        if ($last -lt $first -or $last - $first -gt 500) {
            Write-Host "Bad range: $item" -ForegroundColor Red
            return
        }
        foreach ($n in $first..$last) { if (-not $picks.Contains($n)) { $picks.Add($n) } }
        if ($text -eq "") { continue }
        if (-not $text.StartsWith("-")) {
            Write-Host "Put a space after the result number: $item" -ForegroundColor Red
            return
        }
    }

    # Long forms
    if ($text -match '^--?help$') { $help = $true; continue }
    if ($text -match '^--?drives$') { $allDrives = $true; continue }
    if ($text -match '^--?system$') { $includeSystem = $true; continue }
    if ($text -match '^--?accessed$') { $useAccessed = $true; continue }
    if ($text -match '^--?compare$') { $compare = $true; continue }

    # Short switches, alone or combined: -d, -ds, -ac
    if ($text -match '^--?folder$') { $pickFolder = $true; continue }

    # Short switches, alone or combined: -fc, -ds, -ac
    if ($text -match '^--?[acdfsuxroh]+$') {
        if ($text -match 'a') { $useAccessed = $true }
        if ($text -match 'c') { $compare = $true }
        if ($text -match 'd') { $allDrives = $true }
        if ($text -match 'f') { $pickFolder = $true }
        if ($text -match 's') { $includeSystem = $true }
        if ($text -match 'o') { $wantOutput = $true }
        if ($text -match 'h') { $help = $true }
        if ($text -match 'r') { $sortSize = $true }
        if ($text -match 'u') { $findDupes = $true }
        if ($text -match 'x') { $delete = $true }
        continue
    }

    if ($text -match '^--?[a-z]+$') {
        Write-Host "Unknown switch: $text (try filescan -h)" -ForegroundColor Red
        return
    }

    $num = 0.0
    if ([double]::TryParse($text, [ref]$num)) {
        $numbers.Add($num)
    }
    elseif ($text -match '^\.\.?$|[\\/]') {
        if (-not (Test-Path -LiteralPath $text -PathType Container)) {
            Write-Host "Folder not found: $text" -ForegroundColor Red
            return
        }
        $folder = (Resolve-Path -LiteralPath $text).ProviderPath
    }
    else {
        $Pattern = $text
    }
}
if ($rangeOpen) { Write-Host "The range has no end number." -ForegroundColor Red; return }
if (-not $help -and $delete -and $picks.Count -eq 0) {
    Write-Host "-x needs result numbers, e.g. -x !3" -ForegroundColor Red
    return
}
if (-not $delete -and $picks.Count -gt 1) {
    Write-Host "Only -x takes more than one number." -ForegroundColor Red
    return
}
if ($picks.Count -gt 0) { $pick = $picks[0] }

if ($help) {
    Write-Host @'

FILESCAN: find files by name and age

  filescan resume             Names containing "resume"
  filescan *.pdf              Wildcard search
  filescan resume 30          Modified in the last 30 days
  filescan resume 30 365      Modified between 30 and 365 days ago

SWITCHES (can be combined, e.g. -ds or -ac)
  -a  Use last accessed time          filescan resume 30 -a
  -c  Show accessed and modified      filescan resume 30 -c
  -d  All drives and all folders      filescan resume -d
  -s  Include system files            filescan *.dll -ds
  -f  Pick a folder in a window       filescan resume -f
  .   Search the current folder       filescan resume .
  -o  Save results to a CSV file      f resume -o test.csv  or  -o Downloads\test.csv
  -r  Sort by size, largest first     filescan resume -r
  -u  Show duplicate contents only    filescan resume -u
  -x  Recycle listed results          filescan -x !3 !5  or  -x !1-6
  -h  Show this help                  filescan -h

RESULT NUMBERS
  !3 or [3] opens result 3 in Explorer (it highlights, never launches)
  filescan !3                 From the last saved list
  filescan resume !3          Saved list if it was a "resume" search, else scans
'@
    return
}

# -f opens a folder picker
if ($pickFolder) {
    Add-Type -AssemblyName System.Windows.Forms
    $owner = [System.Windows.Forms.Form]@{ TopMost = $true }
    $dialog = [System.Windows.Forms.FolderBrowserDialog]::new()
    $dialog.Description = "Choose a folder to search"
    $answer = $dialog.ShowDialog($owner)
    $owner.Dispose()
    if ($answer -ne [System.Windows.Forms.DialogResult]::OK) {
        Write-Host "No folder chosen." -ForegroundColor DarkGray
        return
    }
    $folder = $dialog.SelectedPath
}
if ($folder) { $folder = $folder.TrimEnd('\') + '\' }

# Prompt only if there is nothing to search for and no result number
if ($null -eq $pick -and $Pattern -eq "*" -and $numbers.Count -eq 0) {
    $Pattern = Read-Host "Enter search name or pattern (e.g. R*, *.pdf, resume)"
    if ([string]::IsNullOrWhiteSpace($Pattern)) { $Pattern = "*" }
}

# If user typed wildcards (* or ?), use as-is. Otherwise wrap in *word*
$filter = if ($Pattern -match '[\*\?]') { $Pattern } else { "*$Pattern*" }

# Saved list: line 1 is the search name, then one path per line
$cacheDir = Join-Path $env:LOCALAPPDATA "filescan"
$cacheFile = Join-Path $cacheDir "last.txt"

# Show both times, then highlight the file in Explorer
function Show-File([string]$path) {
    if (-not [System.IO.File]::Exists($path)) {
        Write-Host "File no longer exists: $path" -ForegroundColor Red
        return
    }
    $info = [System.IO.FileInfo]::new($path)
    Write-Host "`n$path" -ForegroundColor Green
    Write-Host "Accessed: $($info.LastAccessTime.ToString('yyyy-MM-dd HH:mm'))" -ForegroundColor Yellow
    Write-Host "Modified: $($info.LastWriteTime.ToString('yyyy-MM-dd HH:mm'))" -ForegroundColor Yellow
    Start-Process explorer.exe -ArgumentList "/select,`"$path`""
}

# ------------------------------------------------------------
# 2. Use the saved list for a result number (no scan)
# ------------------------------------------------------------
if ($delete) {
    if (-not [System.IO.File]::Exists($cacheFile)) {
        Write-Host "No saved list yet. Run a search first." -ForegroundColor Red
        return
    }
    $lines = @(Get-Content -LiteralPath $cacheFile -Encoding UTF8)
    $savedName, $savedFolder = "$($lines[0])" -split '\|', 2
    if (($Pattern -ne "*" -and $savedName -ne $filter) -or ($folder -and $savedFolder -ne $folder)) {
        Write-Host "The saved list is from a different search. Run this search first." -ForegroundColor Red
        return
    }

    $targets = foreach ($n in $picks) {
        if ($n -ge $lines.Count - 1) {
            Write-Host "No result $n. Nothing was deleted." -ForegroundColor Red
            return
        }
        $lines[$n + 1]
    }

    Write-Host "`nFiles to send to the Recycle Bin:" -ForegroundColor Yellow
    $targets | ForEach-Object { Write-Host "  $_" }
    if ((Read-Host "Type yes to delete") -ne "yes") {
        Write-Host "Nothing was deleted."
        return
    }

    Add-Type -AssemblyName Microsoft.VisualBasic
    foreach ($path in $targets) {
        if (-not [System.IO.File]::Exists($path)) { Write-Warning "Already gone: $path"; continue }
        try {
            $drive = [System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($path))
            if ($drive.DriveType -ne [System.IO.DriveType]::Fixed) {
                Write-Warning "Skipped, this drive may have no Recycle Bin: $path"
                continue
            }
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($path, 'OnlyErrorDialogs', 'SendToRecycleBin')
            Write-Host "Recycled: $path" -ForegroundColor Green
        }
        catch {
            Write-Warning "Could not delete $path : $($_.Exception.Message)"
        }
    }
    return
}

$noSearchGiven = $Pattern -eq "*" -and $numbers.Count -eq 0 -and -not $folder

if ($null -ne $pick -and [System.IO.File]::Exists($cacheFile)) {
    $lines = @(Get-Content -LiteralPath $cacheFile -Encoding UTF8)
    $savedName, $savedFolder = "$($lines[0])" -split '\|', 2
    $sameSearch = $savedName -eq $filter -and (-not $folder -or $savedFolder -eq $folder)

    if ($lines.Count -gt 1 -and ($noSearchGiven -or $sameSearch)) {
        if ($pick -lt $lines.Count - 1) {
            Show-File $lines[$pick + 1]
        }
        else {
            Write-Host "No result $pick. Saved list has 0 to $($lines.Count - 2)." -ForegroundColor Red
        }
        return
    }
}

if ($null -ne $pick -and $noSearchGiven) {
    Write-Host "No saved list yet. Run a search first." -ForegroundColor Red
    return
}

# Date setup (in days)
$useDateFilter = $numbers.Count -ge 1
$MinDays = 0.0
$MaxDays = 0.0

if ($numbers.Count -ge 2) {
    $numbers.Sort()
    $MinDays = $numbers[0]
    $MaxDays = $numbers[1]
}
elseif ($numbers.Count -eq 1) {
    $MaxDays = $numbers[0]
}

# Build the name matcher once
$checkName = $filter -ne "*"
$wildcard = [System.Management.Automation.WildcardPattern]::new(
    $filter,
    [System.Management.Automation.WildcardOptions]'Compiled, IgnoreCase, CultureInvariant'
)

# ------------------------------------------------------------
# 3. Scope
# ------------------------------------------------------------
$directories = [System.Collections.Generic.Stack[string]]::new()

if ($folder) {
    Write-Host "`n[Scope: $folder]" -ForegroundColor Magenta
    $directories.Push($folder)
}
elseif ($allDrives) {
    Write-Host "`n[Scope: ALL DRIVES, ALL FOLDERS]" -ForegroundColor Magenta
    Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -match '^[A-Za-z]:\\$' } | ForEach-Object {
        $directories.Push($_.Root)
    }
}
else {
    Write-Host "`n[Scope: User Folders & OneDrive] (Tip: Add -d for all drives)" -ForegroundColor DarkCyan
    $directories.Push($env:USERPROFILE)
}

# AppData is skipped unless -d is used
$excludeRegex = [regex]::new(
    '^(?:' + [regex]::Escape("$env:USERPROFILE\AppData\") + '|' + [regex]::Escape("$env:USERPROFILE\Application Data\") + ')',
    [System.Text.RegularExpressions.RegexOptions]'Compiled, IgnoreCase, CultureInvariant'
)

$dateLabel = if ($compare) { "Accessed or Modified" } elseif ($useAccessed) { "Accessed" } else { "Modified" }
Write-Host "Pattern: $filter" -ForegroundColor Yellow
if ($useDateFilter) {
    $now = [datetime]::UtcNow
    $oldBound = $now.AddDays(-$MaxDays)
    $newBound = $now.AddDays(-$MinDays)
    Write-Host "$($dateLabel): $($oldBound.ToLocalTime().ToString('yyyy-MM-dd')) to $($newBound.ToLocalTime().ToString('yyyy-MM-dd'))" -ForegroundColor Yellow
}
Write-Host ""

$results = [System.Collections.Generic.List[object]]::new()
$scanned = 0
$systemFlag = [int][System.IO.FileAttributes]::System
$hiddenFlag = [int][System.IO.FileAttributes]::Hidden
$reparseFlag = [int][System.IO.FileAttributes]::ReparsePoint

# ------------------------------------------------------------
# 4. Traversal Engine
# ------------------------------------------------------------
while ($directories.Count -gt 0) {
    $current = $directories.Pop()

    try {
        foreach ($entry in [System.IO.DirectoryInfo]::new($current).EnumerateFileSystemInfos()) {
            try {
                $attr = [int]$entry.Attributes
                $isSystem = $attr -band $systemFlag
                if ($isSystem -and -not $includeSystem) { continue }

                if ($entry -is [System.IO.DirectoryInfo]) {
                    # System links point to folders found elsewhere, so skip to avoid loops
                    if ($isSystem -and ($attr -band $reparseFlag)) { continue }
                    $path = $entry.FullName
                        if (-not $allDrives -and -not $folder) {
                        if (($attr -band $hiddenFlag) -and -not $isSystem) { continue }
                        if ($excludeRegex.IsMatch($path)) { continue }
                    }
                    $directories.Push($path)
                    continue
                }

                $scanned++
                if ($scanned % 4000 -eq 0) {
                    Write-Host "  ...scanned $scanned files | matched $($results.Count)" -ForegroundColor DarkGray
                }

                if ($checkName -and -not $wildcard.IsMatch($entry.Name)) { continue }

                $writeTime = $entry.LastWriteTimeUtc
                $accessTime = $entry.LastAccessTimeUtc

                if ($useDateFilter) {
                    $fileDate = if ($useAccessed -and -not $compare) { $accessTime } else { $writeTime }
                    $hit = $fileDate -ge $oldBound -and $fileDate -le $newBound
                    if ($compare -and -not $hit) {
                        $hit = $accessTime -ge $oldBound -and $accessTime -le $newBound
                    }
                    if (-not $hit) { continue }
                }

                $results.Add([PSCustomObject]@{
                        Index    = $results.Count
                        Name     = $entry.Name
                        Accessed = $accessTime.ToLocalTime().ToString("yyyy-MM-dd HH:mm")
                        Modified = $writeTime.ToLocalTime().ToString("yyyy-MM-dd HH:mm")
                        SizeMB   = [math]::Round($entry.Length / 1MB, 2)
                        Bytes    = $entry.Length
                        Path     = $entry.FullName
                    })
            }
            catch { continue }
        }
    }
    catch { continue }
}

Write-Host "`nScanned $scanned files. Found $($results.Count) match(es)." -ForegroundColor Cyan

if ($results.Count -eq 0) {
    Write-Warning "No search result was found. Any previously saved list was kept."
        if (-not $allDrives -and -not $folder) {
        Write-Host "Try again with '-d' to search all drives." -ForegroundColor DarkGray
    }
    return
}

if ($sortSize) {
    $results = [System.Collections.Generic.List[object]]@($results | Sort-Object Bytes -Descending)
}

if ($findDupes) {
    Write-Host "Comparing file contents..." -ForegroundColor DarkGray
    $dupes = [System.Collections.Generic.List[object]]::new()
    $group = 0
    $sameSize = $results | Where-Object Bytes -gt 0 | Group-Object Bytes |
    Where-Object Count -gt 1 | Sort-Object { [long]$_.Name } -Descending

    foreach ($size in $sameSize) {
        $hashed = foreach ($file in $size.Group) {
            try {
                # Skip cloud-only files so nothing gets downloaded
                if ([int][System.IO.File]::GetAttributes($file.Path) -band 0x401000) { continue }
                $hash = (Get-FileHash -LiteralPath $file.Path -ErrorAction Stop).Hash
                [PSCustomObject]@{ Hash = $hash; File = $file }
            }
            catch { continue }
        }
        foreach ($same in ($hashed | Group-Object Hash | Where-Object Count -gt 1)) {
            $group++
            foreach ($row in $same.Group) {
                $row.File | Add-Member -NotePropertyName Group -NotePropertyValue $group
                $dupes.Add($row.File)
            }
        }
    }

    if ($dupes.Count -eq 0) {
        Write-Warning "No duplicate contents found. Any previously saved list was kept."
        return
    }
    $results = $dupes
}

if ($sortSize -or $findDupes) {
    for ($i = 0; $i -lt $results.Count; $i++) { $results[$i].Index = $i }
    $total = ($results | Measure-Object Bytes -Sum).Sum / 1MB
    Write-Host "$($results.Count) file(s), $([math]::Round($total, 2)) MB total" -ForegroundColor Cyan
}

# Save the list (overwrites the old one)
try {
    $null = New-Item -ItemType Directory -Path $cacheDir -Force -ErrorAction Stop
        @("$filter|$folder") + @($results.Path) | Set-Content -LiteralPath $cacheFile -Encoding UTF8 -ErrorAction Stop
}
catch {
    Write-Warning "Could not save the result list: $($_.Exception.Message)"
}

if ($wantOutput) {
    Write-Warning "-o needs a file name, e.g. -o records.csv"
}
if ($outFile) {
    # Downloads\x.csv, Desktop\x.csv, Documents\x.csv, a full path, or a bare name (Save As window)
    $places = @{
        downloads = Join-Path $env:USERPROFILE 'Downloads'
        desktop   = [Environment]::GetFolderPath('Desktop')
        documents = [Environment]::GetFolderPath('MyDocuments')
    }
    $first, $rest = $outFile -split '[\\/]', 2
    if ($rest -and $places.ContainsKey($first.ToLower())) {
        $outFile = Join-Path $places[$first.ToLower()] $rest
    }
    elseif ($outFile -notmatch '[\\/]') {
        Add-Type -AssemblyName System.Windows.Forms
        $owner = [System.Windows.Forms.Form]@{ TopMost = $true }
        $dlg = [System.Windows.Forms.SaveFileDialog]::new()
        $dlg.FileName = $outFile
        $dlg.Filter = 'CSV file (*.csv)|*.csv'
        $dlg.InitialDirectory = [Environment]::GetFolderPath('Desktop')
        $answer = $dlg.ShowDialog($owner)
        $owner.Dispose()
        if ($answer -ne [System.Windows.Forms.DialogResult]::OK) {
            Write-Host "Not saved." -ForegroundColor DarkGray
            return
        }
        $outFile = $dlg.FileName
    }
    $csvColumns = @("Name")
    if ($compare -or $useAccessed) { $csvColumns += "Accessed" }
    if ($compare -or -not $useAccessed) { $csvColumns += "Modified" }
    $csvColumns += "SizeMB", "Path"
    if ($findDupes) { $csvColumns = @("Group") + $csvColumns }
    try {
        $results | Select-Object $csvColumns | Export-Csv -LiteralPath $outFile -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
        Write-Host "Saved $($results.Count) result(s) to $outFile" -ForegroundColor Green
    }
    catch {
        Write-Warning "Could not save the CSV: $($_.Exception.Message)"
    }
    return
}

# ------------------------------------------------------------
# 5. Result Actions
# ------------------------------------------------------------
if ($null -ne $pick) {
    if ($pick -lt $results.Count) {
        Show-File $results[$pick].Path
    }
    else {
        Write-Host "No result $pick. Choose 0 to $($results.Count - 1)." -ForegroundColor Red
    }
    return
}

if ($results.Count -eq 1) {
    Show-File $results[0].Path
    return
}

Write-Host ""
$dateColumns = if ($compare) { "Accessed", "Modified" } elseif ($useAccessed) { "Accessed" } else { "Modified" }
$columns = @(@{Label = "#"; Expression = { "[$($_.Index)]" } }, "Name") + @($dateColumns) + @("SizeMB", "Path")
if ($findDupes) { $columns = @($columns[0], "Group") + $columns[1..($columns.Count - 1)] }
$results | Format-Table -Property $columns -AutoSize

Write-Host "Enter [#] to open in Explorer (or press Enter to exit):" -ForegroundColor Yellow
while ($true) {
    $choice = Read-Host "Select file"
    if ([string]::IsNullOrWhiteSpace($choice) -or $choice -match '^[Qq]$') { break }

    if ($choice -match '^\d+$' -and [int]$choice -lt $results.Count) {
        Show-File $results[[int]$choice].Path
        break
    }
    else {
        Write-Host "Invalid number. Choose 0 to $($results.Count - 1)." -ForegroundColor Red
    }
}