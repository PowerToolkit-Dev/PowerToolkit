param(
    [Parameter(Position=0, Mandatory=$false)]
    [string]$Command
)

$scriptDir = $PSScriptRoot
$inGui = [Console]::IsInputRedirected
if ($inGui) { function Clear-Host { } }

function Get-AvailableCommands {
    # Includes toolkit.ps1 (only excludes underhood itself from inspecting itself)
    $files = Get-ChildItem -Path $scriptDir -Filter "*.ps1" -File -ErrorAction SilentlyContinue |
        Where-Object { $_.BaseName -ne 'underhood' }
    
    $map = @{}
    foreach ($f in $files) {
        $map[$f.BaseName.ToLower()] = $f.FullName
    }
    return $map
}
function Get-EditorCommand {
    # 1. User's own choice (set with: setx EDITOR code)
    foreach ($name in @($env:VISUAL, $env:EDITOR)) {
        if ($name -and (Get-Command $name -ErrorAction SilentlyContinue)) {
            return @{ Cmd = $name; Args = @() }
        }
    }
    # 2. VS Code, if installed (--wait makes UnderHood pause until you close the file)
    if (Get-Command code -ErrorAction SilentlyContinue) {
        return @{ Cmd = 'code'; Args = @('--wait') }
    }
    # 3. Always available
    return @{ Cmd = 'notepad.exe'; Args = @() }
}

$commandMap = Get-AvailableCommands

if ([string]::IsNullOrWhiteSpace($Command) -or -not $commandMap.ContainsKey($Command.ToLower())) {
    Clear-Host
    if ($Command) {
        Write-Host "Unknown command: '$Command'" -ForegroundColor Red
        Write-Host ""
    }
    
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "               UNDERHOOD: Managed Commands                  " -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "Directory: $scriptDir" -ForegroundColor DarkGray
    Write-Host "Discovered programs ($($commandMap.Count)):`n" -ForegroundColor DarkGray
    
    $sortedKeys = $commandMap.Keys | Sort-Object
    if ($sortedKeys.Count -eq 0) {
        Write-Host "No scripts found in $scriptDir." -ForegroundColor Yellow
        exit 1
    }

    foreach ($name in $sortedKeys) {
        Write-Host "  underhood " -ForegroundColor DarkGray -NoNewline
        Write-Host ("{0,-16}" -f $name) -ForegroundColor Green -NoNewline
        if ($name -eq "toolkit") { Write-Host " (Dashboard & Menu)" -ForegroundColor DarkGray }
        else { Write-Host "" }
    }
    Write-Host ""
    
    $Command = Read-Host "Select a command to inspect (e.g., toolkit, lockhunt)"
    if ([string]::IsNullOrWhiteSpace($Command) -or -not $commandMap.ContainsKey($Command.ToLower())) {
        Write-Host "Exited." -ForegroundColor DarkGray
        exit 0
    }
}

$commandKey = $Command.ToLower()
$scriptPath = $commandMap[$commandKey]

function Show-Script {
    Clear-Host
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host " UNDERHOOD: $commandKey" -ForegroundColor Cyan
    Write-Host " Path: $scriptPath" -ForegroundColor DarkGray
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host ""

    $lineNumber = 1
    Get-Content -Path $scriptPath | ForEach-Object {
        Write-Host ("{0,4} | {1}" -f $lineNumber, $_)
        $lineNumber++
    }
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Cyan
}

function Read-Action {
    Write-Host ""
    Write-Host "[E] Edit  |  [T] Test  |  [Q] Quit" -ForegroundColor Yellow
    Write-Host ""

    if ($inGui) {
        Write-Host "Tip: to test in a real terminal, type T, press Enter, then type O and press Enter." -ForegroundColor Cyan
        while ($true) {
            $choice = Read-Host "Type E, T or Q and press Enter"
            if ($null -eq $choice) { return "quit" }
            switch ($choice.Trim()) {
                "e" { return "edit" }
                "t" {
                    Write-Host "WARNING: scripts that read key presses will fail here. Test those in a real terminal." -ForegroundColor Yellow
                    $next = "$(Read-Host 'Type O to open a real terminal, or press Enter to test here')".Trim()
                    if ($next -eq 'o') {
                        Start-Process powershell -WindowStyle Normal -ArgumentList '-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", "`"$commandKey`""
                        Write-Host "Opened in a new window. Press T there to test."
                        return "quit"
                    }
                    return "test"
                }
                "q" { return "quit" }
            }
        }
    }

    while ($true) {
        $key = [Console]::ReadKey($true)
        switch ($key.Key) {
            ([ConsoleKey]::E) { return "edit" }
            ([ConsoleKey]::T) { return "test" }
            ([ConsoleKey]::Q) { return "quit" }
            ([ConsoleKey]::Escape) { return "quit" }
        }
        if ($key.Key -eq [ConsoleKey]::C -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {
            return "quit"
        }
    }
}

function Test-Script {
    Clear-Host
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host " TESTING: $commandKey" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    try {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput((Get-Content $scriptPath -Raw), [ref]$null, [ref]$null)
        if ($ast.ParamBlock -and $ast.ParamBlock.Parameters.Count -gt 0) {
            Write-Host "Parameters for this script:" -ForegroundColor Cyan
            foreach ($p in $ast.ParamBlock.Parameters) {
                Write-Host "  -$($p.Name.VariablePath.UserPath) ($($p.StaticType.Name))" -ForegroundColor DarkYellow
            }
            Write-Host ""
        }
    } catch {}

    $arguments = Read-Host "Enter arguments (or press ENTER for none)"

    Write-Host ""
    Write-Host "---------------- Running ----------------" -ForegroundColor DarkGray
    Write-Host ""

    try {
        # Run it exactly as if typed at the prompt, so switches work
        $quotedPath = $scriptPath.Replace("'", "''")
        Invoke-Expression "& '$quotedPath' $arguments"
    }
    catch {
        Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    }

    Write-Host ""
    Write-Host "---------------- Finished ---------------" -ForegroundColor DarkGray
    Read-Host "Press Enter to return to UnderHood"
}

while ($true) {
    Show-Script
    $action = Read-Action
    switch ($action) {
        "edit" {
            $ed = Get-EditorCommand
            if ($inGui) {
                Start-Process -FilePath $ed.Cmd -ArgumentList "`"$scriptPath`""
                Write-Host "Editor opened. Run UnderHood again after saving."
                exit 0
            }
            Start-Process -FilePath $ed.Cmd -ArgumentList (@($ed.Args) + "`"$scriptPath`"") -Wait
        }
        "test" {
            Test-Script
        }
        "quit" {
            Clear-Host
            exit 0
        }
    }
}
