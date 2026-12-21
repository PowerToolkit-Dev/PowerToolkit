<#
.SYNOPSIS
    Local web dashboard for the toolkit. Type 'gui' to open it in your browser, 'gui -stop' to shut it down.
.CATEGORY
    General
#>
param(
    [switch]$Stop,
    [switch]$Help,
    [Alias('v')][switch]$ShowVersion,
    [switch]$ServeInternal,
    [string]$Token,
    [int]$ListenPort = 8765
)

$Version = '0.5'

if ($ShowVersion) { Write-Host "Power Toolkit GUI v$Version"; return }

if ($Help) {
    Write-Host "`nPower Toolkit GUI v$Version" -ForegroundColor Cyan
    Write-Host @'

GUI: a local web dashboard for the toolkit

  gui          Open the dashboard in your browser (starts it quietly in the background first time)
  gui -stop    Shut the dashboard down
  gui -h       Show this help
  
  In a browser: http://127.0.0.1:8765/  (the server must be running; needs a password set to sign in)

  Ctrl+Shift+6  Inside the dashboard: shut everything down at once

Nothing here is reachable from outside this PC. It only talks to 127.0.0.1.
Every .ps1 in this folder (except gui.ps1) shows up automatically. Refresh the page after adding one.
'@
    return
}

$dataDir = Join-Path $env:LOCALAPPDATA 'PowerToolkit'
$lockFile = Join-Path $dataDir 'gui.lock'
$themeFile = Join-Path $dataDir 'gui-theme.txt'
$logFile = Join-Path $dataDir 'gui-activity.enc'
$passFile = Join-Path $dataDir 'gui-pass.bin'
Add-Type -AssemblyName System.Security
New-Item -ItemType Directory -Path $dataDir -Force -ErrorAction SilentlyContinue | Out-Null

function Get-LockInfo {
    if (-not (Test-Path $lockFile)) { return $null }
    try { Get-Content $lockFile -Raw | ConvertFrom-Json } catch { $null }
}
function Test-ServerAlive($info) {
    if (-not $info) { return $false }
    try { [void](Get-Process -Id $info.Pid -ErrorAction Stop); $true } catch { $false }
}

# The token on disk is DPAPI-encrypted: only this Windows user can read it
function Protect-Token([string]$t) { ConvertFrom-SecureString (ConvertTo-SecureString $t -AsPlainText -Force) }
function Unprotect-Token([string]$t) { [Net.NetworkCredential]::new('', (ConvertTo-SecureString $t)).Password }
function Open-Dashboard($info) {
    try {
        $r = Invoke-RestMethod "http://127.0.0.1:$($info.Port)/api/ticket" -Method Post -Headers @{ 'X-Toolkit-Token' = (Unprotect-Token $info.Token) } -TimeoutSec 5
        Start-Process "http://127.0.0.1:$($info.Port)/?k=$($r.k)"
    }
    catch { Write-Host "Could not open the GUI. Run 'gui -stop', then 'gui'." -ForegroundColor Red }
}

# ------------------------------------------------------------
# gui -stop
# ------------------------------------------------------------
if ($Stop) {
    $info = Get-LockInfo
    if (Test-ServerAlive $info) {
        try {
            Invoke-WebRequest "http://127.0.0.1:$($info.Port)/api/quit" -Method Post -Headers @{ 'X-Toolkit-Token' = (Unprotect-Token $info.Token) } -TimeoutSec 3 -UseBasicParsing -ErrorAction Stop | Out-Null
        }
        catch { Stop-Process -Id $info.Pid -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 300
    }
    Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
    Write-Host "GUI stopped." -ForegroundColor Green
    return
}

# ------------------------------------------------------------
# Plain 'gui': already running? just open the browser. Otherwise start it hidden.
# ------------------------------------------------------------
if (-not $ServeInternal) {
    $info = Get-LockInfo
    if (Test-ServerAlive $info) {
        Open-Dashboard $info
        Write-Host "GUI already running." -ForegroundColor Green
        return
    }
    Remove-Item $lockFile -Force -ErrorAction SilentlyContinue

    # Random token from the Windows crypto generator, handed over by environment (not the command line)
    $chars = [char[]]'0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz'
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $bytes = New-Object byte[] 32; $rng.GetBytes($bytes)
    $env:PTK_TOKEN = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
    Start-Process powershell -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"",
        '-ServeInternal', '-ListenPort', $ListenPort
    )
    Remove-Item Env:PTK_TOKEN

    $deadline = (Get-Date).AddSeconds(8)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 300
        if (Test-ServerAlive (Get-LockInfo)) { break }
    }
    $info = Get-LockInfo
    if (-not (Test-ServerAlive $info)) {
        Write-Host "Could not start the GUI server. Try again, or check nothing else uses port $ListenPort." -ForegroundColor Red
        return
    }
    Open-Dashboard $info
    Write-Host "GUI started." -ForegroundColor Green
    return
}

# ============================================================
# From here down: this IS the hidden background server process
# ============================================================
$ToolsDir = $PSScriptRoot

$Token = $env:PTK_TOKEN
Remove-Item Env:PTK_TOKEN -ErrorAction SilentlyContinue
if (-not $Token) { return }

# Optional per-tool extras. Any script not listed here still works.
$extras = @{
    filescan = @{ Mode = 'filescan' }
    battery  = @{ FixedArgs = '-once' }
    overview = @{ FixedArgs = '-once' }
    update   = @{ FixedArgs = '-Check' }
    printer  = @{ Menu = @('-v|See the queue', '-r|Restart the spooler', '-s|Status / find printers', '-p|Ping a printer', '-b|Find broken setups', '6|Cancel jobs', '7|Set default printer', '8|Print test page', '9|Remove a printer', '10|Remove unused drivers', '11|Switch WSD to fixed IP') }
}

function Get-Tools {
    $map = [ordered]@{}
    foreach ($f in Get-ChildItem -LiteralPath $ToolsDir -Filter *.ps1 -File | Where-Object { $_.BaseName -notin 'gui', 'f', 't', 'home' } | Sort-Object Name) {
        $id = $f.BaseName
        $src = Get-Content -LiteralPath $f.FullName -Raw
        $x = $extras[$id]
        $desc = if ($src -match '(?s)\.SYNOPSIS\s*(.*?)(?=\r?\n\s*\.[A-Z]+|#>)') { $Matches[1].Trim() } else { '' }
        $cat = if ($src -match '(?m)^\s*\.CATEGORY\s*\r?\n\s*(.+?)\s*$') { $Matches[1] } else { 'Other' }
        $switches = @()
        if (-not $x.Menu) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)
            if ($ast.ParamBlock) {
                foreach ($p in $ast.ParamBlock.Parameters) {
                    $n = $p.Name.VariablePath.UserPath
                    if ($p.StaticType -ne [switch] -or $n -in 'h', 'help', 'ServeInternal') { continue }
                    if ($x.FixedArgs -eq "-$n") { continue }
                    $tip = if ($src -match "(?m)^\s*$([regex]::Escape($id))\s+-$n\s{2,}(.+?)\s*$") { $Matches[1] } else { "-$n" }
                    $switches += @{ Flag = "-$n"; Tip = $tip }
                }
            }
        }
        $manual = if ($src -match '(?s)if\s*\(\s*\$(?:h|help)\b[^@]{0,300}@[''"]\r?\n(.*?)\r?\n[''"]@') { $Matches[1] } elseif ($src -match '(?s)<#(.*?)#>') { $Matches[1] } else { 'No help written yet.' }
        $usage = @($manual -split '\r?\n' | Where-Object { $_ -match "^\s*$([regex]::Escape($id))(\s|$)" } | ForEach-Object { $_.Trim() }) -join "`n"
        $map[$id] = @{ Manual = $manual.Trim(); Usage = $usage; Id = $id; Name = $id.Substring(0, 1).ToUpper() + $id.Substring(1); Category = $cat; Desc = $desc; Switches = @($switches)
            Menu = @($x.Menu | Where-Object { $_ }); Mode = "$($x.Mode)"; FixedArgs = "$($x.FixedArgs)"
            Elevates = [bool]($src -match '(?m)^\s*\.REQUIRESADMIN') 
        }
    }
    $map
}

# Shared, thread-safe: holds currently-running tool processes, keyed by session id
$procs = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new()
# Background runspaces currently streaming a tool's output; swept each loop tick
$streamWorkers = [System.Collections.Generic.List[object]]::new()

# ------------------------------------------------------------
# Logging
# ------------------------------------------------------------
function Protect-Bytes([byte[]]$b, $key) { [Security.Cryptography.ProtectedData]::Protect($b, $key, 'CurrentUser') }
function Unprotect-Bytes([byte[]]$b, $key) { [Security.Cryptography.ProtectedData]::Unprotect($b, $key, 'CurrentUser') }
# The saved password (itself encrypted) is mixed into the log encryption
function Get-LogKey {
    if (Test-Path $passFile) { , (Unprotect-Bytes ([IO.File]::ReadAllBytes($passFile)) $null) } else { $null }
}
function ConvertTo-LogLine([string]$text, $key) { [Convert]::ToBase64String((Protect-Bytes ([Text.Encoding]::UTF8.GetBytes($text)) $key)) }
function Read-Log {
    if (-not (Test-Path $logFile)) { return @() }
    $key = Get-LogKey
    foreach ($l in Get-Content $logFile) {
        try { [Text.Encoding]::UTF8.GetString((Unprotect-Bytes ([Convert]::FromBase64String($l)) $key)) } catch { '[unreadable entry]' }
    }
}
function Add-Log([string]$action, [string]$detail = '') {
    try {
        if ((Test-Path $logFile) -and (Get-Item $logFile).Length -gt 2MB) { Move-Item $logFile "$logFile.old" -Force }
        $line = "{0}  {1,-16} {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $action, $detail
        Add-Content -Path $logFile -Value (ConvertTo-LogLine $line (Get-LogKey)) -Encoding ASCII
    }
    catch { }
}
function Set-LogPassword([string]$password) {
    $old = @(Read-Log)
    if ($password) { [IO.File]::WriteAllBytes($passFile, (Protect-Bytes ([Text.Encoding]::UTF8.GetBytes($password)) $null)) }
    else { Remove-Item $passFile -Force -ErrorAction SilentlyContinue }
    $key = Get-LogKey
    Set-Content -Path $logFile -Value @($old | ForEach-Object { ConvertTo-LogLine $_ $key }) -Encoding ASCII
}

function Split-Args([string]$s) {
    if (-not $s) { return @() }
    $re = [regex]'"([^"]*)"|(\S+)'
    @($re.Matches($s) | ForEach-Object { if ($_.Groups[1].Success) { $_.Groups[1].Value } else { $_.Groups[2].Value } })
}

function Get-Theme {
    $defaults = [ordered]@{ bg = '#11141b'; panel = '#1a1f29'; panel2 = '#222938'; text = '#e8ecf2'; muted = '#8b95a7'; accent = '#8b5cf6'; danger = '#ef4444' }
    if (Test-Path $themeFile) {
        foreach ($line in Get-Content $themeFile -ErrorAction SilentlyContinue) {
            if ($line -match '^([a-z0-9]+)=(#[0-9a-fA-F]{3,8})$') { $defaults[$Matches[1]] = $Matches[2] }
        }
    }
    $defaults
}
function Save-Theme([string]$json) {
    $t = $json | ConvertFrom-Json
    $allowed = 'bg', 'panel', 'panel2', 'text', 'muted', 'accent', 'danger'
    $lines = foreach ($k in $allowed) {
        $v = $t.$k
        if ($v -match '^#[0-9a-fA-F]{3,8}$') { "$k=$v" }
    }
    Set-Content -Path $themeFile -Value $lines -Encoding UTF8
}

# Streams raw output as it arrives, so prompts with no newline show immediately
$streamWorkerSB = {
    param($context, $argLine, $sid, $procs, $csv)
    $proc = $null
    $res = $context.Response
    function Send([string]$t) {
        $b = [Text.Encoding]::UTF8.GetBytes($t)
        $res.OutputStream.Write($b, 0, $b.Length); $res.OutputStream.Flush()
    }
    try {
        $res.ContentType = 'text/plain; charset=utf-8'
        $res.SendChunked = $true
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'powershell'
        $psi.Arguments = $argLine
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $procs[$sid] = $proc

        $streams = @($proc.StandardOutput, $proc.StandardError)
        $bufs = @((New-Object char[] 4096), (New-Object char[] 4096))
        $tasks = @($streams[0].ReadAsync($bufs[0], 0, 4096), $streams[1].ReadAsync($bufs[1], 0, 4096))
        $last = Get-Date
        while ($tasks[0] -or $tasks[1]) {
            $got = $false
            foreach ($i in 0, 1) {
                if ($tasks[$i] -and $tasks[$i].IsCompleted) {
                    $n = $tasks[$i].Result
                    if ($n -gt 0) {
                        Send ([string]::new($bufs[$i], 0, $n)); $got = $true
                        $tasks[$i] = $streams[$i].ReadAsync($bufs[$i], 0, 4096)
                    }
                    else { $tasks[$i] = $null }
                }
            }
            if ($got) { $last = Get-Date; continue }
            $idle = ((Get-Date) - $last).TotalSeconds
            if ($proc.HasExited -and $idle -gt 2) { break }
            if ($idle -gt 180) { Send "`n[Stopped after 180 seconds with no activity.]`n"; break }
            Start-Sleep -Milliseconds 50
        }
        if ($csv -and (Test-Path $csv)) {
            $rows = @(Import-Csv -LiteralPath $csv)
            Send ([string][char]30 + (ConvertTo-Json -InputObject $rows -Compress))
        }
    }
    catch { try { Send "`n[Error: $($_.Exception.Message)]`n" } catch { } }
    finally {
        if ($proc) {
            if (-not $proc.HasExited) { & taskkill.exe /PID $proc.Id /T /F 2>$null | Out-Null }
            $gone = $null; [void]$procs.TryRemove($sid, [ref]$gone)
        }
        if ($csv) { Remove-Item $csv -Force -ErrorAction SilentlyContinue }
        try { $res.OutputStream.Close() } catch { }
    }
}

# ------------------------------------------------------------
# Page template
# ------------------------------------------------------------
$pageTemplate = @'
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Power Toolkit</title>
<style>
:root{
  --bg:__BG__; --panel:__PANEL__; --panel2:__PANEL2__; --text:__TEXT__; --muted:__MUTED__; --accent:__ACCENT__; --danger:__DANGER__;
}
*{box-sizing:border-box}
html,body{height:100%;margin:0}
body{background:var(--bg);color:var(--text);font:14px/1.5 system-ui,-apple-system,"Segoe UI",sans-serif;overflow:hidden}
#app{display:flex;height:100%}
#sidebar{width:220px;background:var(--panel);border-right:1px solid #ffffff14;padding:16px 10px;overflow-y:auto;flex-shrink:0}
#sidebar h1{font-size:1.05rem;margin:4px 8px 16px;color:var(--text)}
.cat{color:var(--muted);font-size:.72rem;text-transform:uppercase;letter-spacing:.06em;margin:14px 8px 4px}
.toolbtn{display:flex;align-items:center;gap:8px;width:100%;text-align:left;background:none;border:none;color:var(--text);padding:9px 8px;border-radius:8px;cursor:pointer;font-size:.9rem}
.toolbtn:hover{background:var(--panel2)}
.toolbtn .ico{color:var(--accent);font-weight:700;font-size:.75rem}
#desktop{flex:1;position:relative;overflow:hidden;background:radial-gradient(circle at 20% 15%, #ffffff08, transparent 60%)}
.snapghost{position:absolute;background:var(--accent);opacity:.18;border:2px solid var(--accent);border-radius:8px;pointer-events:none;display:none}
.win.active{border:2px solid var(--accent)}
.rz{position:absolute;z-index:5}
.win.maximized .rz{display:none}
.win{position:absolute;min-width:340px;min-height:220px;background:var(--panel);border:1px solid #ffffff1a;border-radius:12px;box-shadow:0 14px 40px #00000055;display:flex;flex-direction:column;overflow:hidden}
.win.maximized{border-radius:0;left:0 !important;top:0 !important;width:100% !important;height:100% !important}
.win .title{background:var(--panel2);padding:9px 12px;display:flex;align-items:center;cursor:move;user-select:none}
.win .title span{flex:1;font-weight:600}
.win .close{background:none;border:none;color:var(--muted);font-size:1.1rem;cursor:pointer;padding:0 6px}
.win .close:hover{color:var(--danger)}
.win .body{flex:1;padding:14px;overflow:auto;display:flex;flex-direction:column;min-height:0}
.row{display:flex;gap:8px;margin-bottom:10px}
input[type=text]{flex:1;background:var(--panel2);border:1px solid #ffffff1a;color:var(--text);padding:8px 10px;border-radius:8px;font:inherit}
button.action{background:var(--accent);border:none;color:#0b0f14;font-weight:700;padding:8px 14px;border-radius:8px;cursor:pointer}
button.action:hover{filter:brightness(1.08)}
button.action:disabled{opacity:.5;cursor:default}
button.ghost{background:none;border:1px solid #ffffff2a;color:var(--text);padding:6px 10px;border-radius:7px;cursor:pointer}
button.action.stopbtn{background:var(--danger);color:#fff}
.quickrow{display:flex;flex-wrap:wrap;gap:6px;margin-bottom:10px}
.quickbtn{background:var(--panel2);border:1px solid #ffffff22;color:var(--text);padding:6px 10px;border-radius:7px;cursor:pointer;font-family:ui-monospace,Consolas,monospace;font-size:.8rem}
.quickbtn:hover{border-color:var(--accent)}
.quickbtn.active{background:var(--accent);color:#0b0f14;border-color:var(--accent)}
.desc{color:var(--muted);margin-bottom:10px}
.link{color:var(--accent);cursor:pointer;text-decoration:underline}
pre.term{flex:1;background:#00000050;border-radius:8px;padding:10px;white-space:pre-wrap;word-break:break-word;font-family:ui-monospace,Consolas,monospace;font-size:.82rem;overflow:auto;margin:0 0 10px}
table{width:100%;border-collapse:collapse;font-size:.85rem}
th,td{padding:6px 8px;border-bottom:1px solid #ffffff14;text-align:left}
th{color:var(--muted)}
.spin,.status{color:var(--muted);font-size:.85rem;align-self:center}
.themerow{display:flex;align-items:center;justify-content:space-between;margin-bottom:10px}
input[type=color]{width:46px;height:30px;border:none;background:none;cursor:pointer}
.hint{color:var(--muted);font-size:.78rem;margin-top:10px}
html[data-sb="slim"] ::-webkit-scrollbar{width:6px;height:6px}
html[data-sb="wide"] ::-webkit-scrollbar{width:12px;height:12px}
html[data-sb="hidden"] ::-webkit-scrollbar{display:none}
html:not([data-sb="system"]) ::-webkit-scrollbar-track,html:not([data-sb="system"]) ::-webkit-scrollbar-corner{background:transparent}
html:not([data-sb="system"]) ::-webkit-scrollbar-thumb{background:color-mix(in srgb,var(--accent) 75%,black);border-radius:6px}

</style>
</head>
<body>
<div id="app">
  <div id="sidebar">
    <button class="ghost" onclick="popOut()" title="Open in its own window">&#8599;</button>
    <h1>Power Toolkit</h1>
    <div id="toolList"></div>
    <div class="cat">Dashboard</div>
    <button class="toolbtn" onclick="openManual()"><span class="ico">[MN]</span> Manual</button>
    <button class="toolbtn" onclick="openSettings()"><span class="ico">[ST]</span> Settings</button>
    <button class="toolbtn" onclick="openLogWindow()"><span class="ico">[LG]</span> Activity Log</button>
    <button class="toolbtn" onclick="quitServer()"><span class="ico">[X]</span> Quit dashboard</button>
  </div>
  <div id="desktop"><div class="snapghost" id="ghost"></div><button class="ghost" onclick="toggleSidebar()" style="position:absolute;left:8px;bottom:8px;z-index:99999;background:var(--panel)">&#9776; Tools</button></div>
</div>
<script>
let TOKEN = sessionStorage.getItem("ptk") || "";
let zTop = 10;
const desktop = document.getElementById("desktop");
const ghost = document.getElementById("ghost");

async function api(path, method, body) {
  const r = await fetch(path, {method: method||"GET", headers: {"Content-Type":"application/json","X-Toolkit-Token":TOKEN}, body: body?JSON.stringify(body):undefined});
  const ct = r.headers.get("content-type")||"";
  const data = ct.includes("json") ? await r.json() : await r.text();
  if (!r.ok) throw new Error(typeof data === "string" ? data : JSON.stringify(data));
  return data;
}

function toggleMaximize(win) {
  if (win.classList.contains("maximized")) {
    win.classList.remove("maximized");
    win.style.left = win.dataset.preLeft; win.style.top = win.dataset.preTop;
    win.style.width = win.dataset.preW; win.style.height = win.dataset.preH;
  } else {
    win.dataset.preLeft = win.style.left; win.dataset.preTop = win.style.top;
    win.dataset.preW = win.style.width; win.dataset.preH = win.style.height;
    win.classList.add("maximized");
  }
}

// Edges snap to that half; corners (checked first) snap to that quarter; top = full screen.
function snapZoneFor(x, y, rect) {
  const edge = 46, corner = 90;
  if (x < corner && y < corner) return "tl";
  if (x > rect.width - corner && y < corner) return "tr";
  if (x < corner && y > rect.height - corner) return "bl";
  if (x > rect.width - corner && y > rect.height - corner) return "br";
  if (y < edge) return "max";
  if (y > rect.height - edge) return "bottom";
  if (x < edge) return "left";
  if (x > rect.width - edge) return "right";
  return null;
}
function rectForZone(zone, rect) {
  const w = rect.width, h = rect.height;
  switch (zone) {
    case "left": return {l:0, t:0, w:w/2, h:h};
    case "right": return {l:w/2, t:0, w:w/2, h:h};
    case "max": return {l:0, t:0, w:w, h:h};
    case "bottom": return {l:0, t:h/2, w:w, h:h/2};
    case "tl": return {l:0, t:0, w:w/2, h:h/2};
    case "tr": return {l:w/2, t:0, w:w/2, h:h/2};
    case "bl": return {l:0, t:h/2, w:w/2, h:h/2};
    case "br": return {l:w/2, t:h/2, w:w/2, h:h/2};
    default: return null;
  }
}

function makeInteractive(win, handle) {
  let mode = null, ox=0, oy=0, curZone=null;
  handle.addEventListener("contextmenu", e => e.preventDefault());
  handle.addEventListener("dblclick", e => { e.preventDefault(); toggleMaximize(win); });
  handle.addEventListener("mousedown", e => {
    if (win.classList.contains("maximized")) return;
    win.style.zIndex = ++zTop;
    if (e.button === 0) { mode = "move"; ox = e.clientX - win.offsetLeft; oy = e.clientY - win.offsetTop; }
    else if (e.button === 2) { mode = "snap"; e.preventDefault(); }
  });
  document.addEventListener("mousemove", e => {
    if (mode === "move") {
      win.style.left = Math.max(0, e.clientX - ox) + "px";
      win.style.top = Math.max(0, e.clientY - oy) + "px";
    } else if (mode === "snap") {
      const rect = desktop.getBoundingClientRect();
      curZone = snapZoneFor(e.clientX - rect.left, e.clientY - rect.top, rect);
      const r = rectForZone(curZone, rect);
      if (r) { ghost.style.display="block"; ghost.style.left=r.l+"px"; ghost.style.top=r.t+"px"; ghost.style.width=r.w+"px"; ghost.style.height=r.h+"px"; }
      else { ghost.style.display = "none"; }
    }
  });
  document.addEventListener("mouseup", () => {
    if (mode === "snap" && curZone) {
      const rect = desktop.getBoundingClientRect();
      if (curZone === "max") { if (!win.classList.contains("maximized")) toggleMaximize(win); }
      else {
        win.classList.remove("maximized");
        const r = rectForZone(curZone, rect);
        win.style.left = r.l+"px"; win.style.top = r.t+"px"; win.style.width = r.w+"px"; win.style.height = r.h+"px";
      }
    }
    mode = null; curZone = null; ghost.style.display = "none";
  });
}

function keepOnScreen(win) {
  if (win.classList.contains("maximized")) return;
  const rect = desktop.getBoundingClientRect();
  const maxLeft = Math.max(0, rect.width - 60);
  const maxTop = Math.max(0, rect.height - 40);
  let left = parseFloat(win.style.left) || 0;
  let top = parseFloat(win.style.top) || 0;
  let width = win.offsetWidth, height = win.offsetHeight;
  if (width > rect.width) { win.style.width = Math.max(300, rect.width - 20) + "px"; width = win.offsetWidth; }
  if (height > rect.height) { win.style.height = Math.max(200, rect.height - 20) + "px"; height = win.offsetHeight; }
  if (left + 60 > rect.width) left = Math.max(0, rect.width - 60);
  if (top + 40 > rect.height) top = Math.max(0, rect.height - 40);
  win.style.left = left + "px";
  win.style.top = top + "px";
}

window.addEventListener("resize", () => {
  desktop.querySelectorAll(".win").forEach(keepOnScreen);
});

function focusWin(win) {
  desktop.querySelectorAll(".win").forEach(w => w.classList.toggle("active", w === win));
  win.style.zIndex = ++zTop;
}

function addResizers(win) {
  const E = 7;
  ["n","s","e","w","ne","nw","se","sw"].forEach(d => {
    const h = document.createElement("div"); h.className = "rz";
    const s = h.style, corner = d.length === 2;
    s.cursor = d + "-resize";
    if (d.includes("n")) s.top = 0; if (d.includes("s")) s.bottom = 0;
    if (d.includes("w")) s.left = 0; if (d.includes("e")) s.right = 0;
    s.width = (d === "n" || d === "s") ? "100%" : E + "px";
    s.height = (d === "e" || d === "w") ? "100%" : E + "px";
    if (corner) { s.width = s.height = "14px"; s.zIndex = 6; }
    h.onpointerdown = e => {
      e.preventDefault(); h.setPointerCapture(e.pointerId); focusWin(win);
      const x = e.clientX, y = e.clientY, l = win.offsetLeft, t = win.offsetTop, w = win.offsetWidth, ht = win.offsetHeight;
      h.onpointermove = m => {
        const dx = m.clientX - x, dy = m.clientY - y;
        if (d.includes("e")) win.style.width = Math.max(340, w + dx) + "px";
        if (d.includes("s")) win.style.height = Math.max(220, ht + dy) + "px";
        if (d.includes("w")) { const nw = Math.max(340, w - dx); win.style.width = nw + "px"; win.style.left = (l + w - nw) + "px"; }
        if (d.includes("n")) { const nh = Math.max(220, ht - dy); win.style.height = nh + "px"; win.style.top = (t + ht - nh) + "px"; }
      };
      h.onpointerup = () => h.onpointermove = null;
    };
    win.appendChild(h);
  });
}

function newWindow(title, w, h) {
  const win = document.createElement("div");
  win.className = "win";
  win.style.width = w + "px"; win.style.height = h + "px";
  win.style.left = (60 + Math.random()*120) + "px"; win.style.top = (40 + Math.random()*90) + "px";
  win.innerHTML = '<div class="title"><span></span><button class="close">\u2715</button></div><div class="body"></div>';
  win.querySelector(".title span").textContent = title;
  win.querySelector(".close").onclick = () => { win.dispatchEvent(new Event("toolkit-close")); win.remove(); };
  win.addEventListener("mousedown", () => focusWin(win));
  desktop.appendChild(win);
  makeInteractive(win, win.querySelector(".title"));
  addResizers(win);
  focusWin(win);
  return win;
}

function openTool(tool) {
  const win = newWindow(tool.Name, 720, 500);
  const body = win.querySelector(".body");
  body.innerHTML = '<p class="desc"></p><div class="quickrow"></div><pre class="term"></pre><div class="row"><input type="text" class="inbox"><button class="action">Run</button></div>';
    const how = tool.Usage ? "Type only what comes after the tool name:\n" + tool.Usage : "Click any buttons you want, then press Run.";
  const d = body.querySelector(".desc");
  d.style.cssText = "white-space:pre-wrap;max-height:120px;overflow:auto;flex-shrink:0";
  d.textContent = tool.Desc + (tool.Elevates ? " May open a Windows admin prompt." : "") + "\n\n" + how;
  const out = body.querySelector(".term"), inbox = body.querySelector(".inbox"), runBtn = body.querySelector(".action"), quick = body.querySelector(".quickrow");
  const active = new Set();
  let sid = null;

  function append(node) {
    const atBottom = out.scrollHeight - out.scrollTop - out.clientHeight < 40;
    out.append(node);
    if (atBottom) out.scrollTop = out.scrollHeight;
  }
  function setRunning(on) {
    runBtn.textContent = on ? "Stop" : "Run";
    runBtn.classList.toggle("stopbtn", on);
    inbox.placeholder = on ? "Type a response and press Enter" : "Arguments (optional), then Enter";
  }
  function showRows(rows) {
    rows = [].concat(rows);
    append("\n" + rows.length + " result(s)\n");
    rows.forEach((r, i) => {
      const a = document.createElement("span"); a.className = "link"; a.textContent = "open";
      a.onclick = () => api("/api/open", "POST", {path: r.Path}).catch(e => append("\n" + e.message + "\n"));
      append("#" + (i+1) + " ["); append(a);
      append("] " + Object.keys(r).filter(k => k !== "Path").map(k => r[k]).join("  ") + "\n    " + r.Path + "\n");
    });
  }
  async function start(args) {
    if (sid) return;
    const id = sid = crypto.randomUUID();
    out.textContent = "> " + tool.Name + " " + args + "\n";
    setRunning(true);
    let rows = null;
    try {
      const r = await fetch("/api/run", {method:"POST", headers:{"X-Toolkit-Token":TOKEN}, body: JSON.stringify({tool: tool.Id, args, sid: id})});
      if (!r.ok) throw new Error(await r.text());
      const reader = r.body.getReader(), dec = new TextDecoder();
      for (;;) {
        const {value, done} = await reader.read();
        if (done) break;
        let text = dec.decode(value, {stream:true});
        if (rows !== null) { rows += text; continue; }
        const cutAt = text.indexOf("\x1e");
        if (cutAt >= 0) { rows = text.slice(cutAt + 1); text = text.slice(0, cutAt); }
        append(text);
      }
      if (rows !== null) showRows(JSON.parse(rows));
      append("\n[finished]\n");
    } catch (e) { append("\n[" + e.message + "]\n"); }
    if (sid === id) { sid = null; setRunning(false); }
  }
  const stop = () => { if (sid) api("/api/kill", "POST", {sid}).catch(()=>{}); };
  const fullArgs = () => [inbox.value, ...active].join(" ").trim();
  const go = () => { const a = fullArgs(); inbox.value = ""; start(a); };
  runBtn.onclick = () => sid ? stop() : go();
  inbox.addEventListener("keydown", e => {
    if (e.key !== "Enter") return;
    if (!sid) return go();
    const text = inbox.value; inbox.value = ""; append(text + "\n");
    api("/api/input", "POST", {sid, text}).catch(err => append("[" + err.message + "]\n"));
  });
  function button(label, tip, onClick) {
    const b = document.createElement("button"); b.className = "quickbtn"; b.textContent = label; b.title = tip;
    b.onclick = () => onClick(b); quick.appendChild(b);
  }
  tool.Switches.forEach(s => button(s.Flag, s.Tip, b => {
    b.classList.toggle("active") ? active.add(s.Flag) : active.delete(s.Flag);
  }));
  tool.Menu.forEach(m => {
    const [val, tip] = m.split("|");
    button(val, tip, () => {
      if (val.startsWith("-")) return start(val);
      if (sid) api("/api/input", "POST", {sid, text: val}).then(() => append(val + "\n"));
      else append("\nRun the tool first, then pick " + val + ".\n");
    });
  });
  win.addEventListener("toolkit-close", stop);
  setRunning(false);
  inbox.focus();
}

async function openManual() {
  const tools = [].concat(await api("/api/tools")).sort((a, b) => a.Name.localeCompare(b.Name));
  const win = newWindow("Manual", 560, 520);
  const body = win.querySelector(".body");
  body.innerHTML = '<div class="row"><select style="flex:1;background:var(--panel2);color:var(--text);border:1px solid var(--accent);border-radius:8px;padding:8px;font:inherit"></select></div><pre class="term"></pre>';
  const pick = body.querySelector("select"), page = body.querySelector("pre");
  tools.forEach(t => pick.add(new Option(t.Name, t.Id)));
  function show() {
    const t = tools[pick.selectedIndex];
    if (!t) return;
    const flags = t.Switches.map(s => s.Flag + "  " + s.Tip).concat(t.Menu.map(m => m.replace("|", "  ")));
    page.textContent = t.Name + "\n\n" + t.Desc + "\n\n" + t.Manual + (flags.length ? "\n\nButtons:\n" + flags.join("\n") : "");
    page.scrollTop = 0;
  }
  pick.onchange = show;
  show();
}
function toggleSidebar() {
  const s = document.getElementById("sidebar");
  s.style.display = s.style.display === "none" ? "" : "none";
  desktop.querySelectorAll(".win").forEach(keepOnScreen);
}

function openSettings() {
  const win = newWindow("Settings", 380, 500);
  const body = win.querySelector(".body");
  body.innerHTML = '<p class="desc">Colours</p>';
  const keys = [["bg","Background"],["panel","Panel"],["panel2","Panel (alt)"],["text","Text"],["accent","Accent"],["danger","Danger"]];
  const css = k => getComputedStyle(document.documentElement).getPropertyValue("--"+k).trim();
  keys.forEach(([k,label]) => {
    const row = document.createElement("div"); row.className = "themerow";
    row.innerHTML = '<span>'+label+'</span><input type="color">';
    const input = row.querySelector("input");
    input.value = css(k);
    input.oninput = () => document.documentElement.style.setProperty("--"+k, input.value);
    body.appendChild(row);
  });
  body.insertAdjacentHTML("beforeend", '<button class="action">Save colours</button><p class="desc" style="margin-top:16px">Log password (leave empty to remove)</p><div class="row"><input type="password" class="inbox" autocomplete="new-password" style="flex:1;background:var(--panel2);color:var(--text);border:1px solid #ffffff1a;padding:8px;border-radius:8px"><button class="action">Set password</button></div><span class="status"></span>');
  const [save, setPw] = body.querySelectorAll("button.action");
  const status = body.querySelector(".status"), pw = body.querySelector(".inbox");
  save.onclick = async () => {
    const theme = {}; keys.forEach(([k]) => theme[k] = css(k));
    await api("/api/theme", "POST", theme); status.textContent = "Colours saved.";
  };

  body.insertAdjacentHTML("beforeend", '<p class="desc" style="margin-top:16px">Scroll bars</p><div class="quickrow sbrow"></div>');
  [["slim","Slim"],["wide","Wide"],["hidden","Hidden"],["system","System"]].forEach(([val, label]) => {
    const b = document.createElement("button"); b.className = "quickbtn"; b.textContent = label;
    b.classList.toggle("active", document.documentElement.dataset.sb === val);
    b.onclick = () => {
      document.documentElement.dataset.sb = val; localStorage.setItem("sb", val);
      body.querySelectorAll(".sbrow button").forEach(x => x.classList.toggle("active", x === b));
    };
    body.querySelector(".sbrow").appendChild(b);
  });

   const oldPw = pw.cloneNode();
  oldPw.className = ""; oldPw.placeholder = "Current password (if set)"; pw.placeholder = "New password";
  oldPw.style.cssText += ";flex:none;margin-bottom:8px";
  pw.parentElement.before(oldPw);
  status.insertAdjacentHTML("afterend", '<p class="hint">There is no password reset, because everything is local. If you forget it, delete gui-pass.bin and gui-activity.enc in %LOCALAPPDATA%\\PowerToolkit. Your log history will be lost.</p>');
  setPw.onclick = async () => {
    try {
      await api("/api/password", "POST", {password: pw.value, old: oldPw.value});
      status.textContent = pw.value ? "Password saved." : "Password removed."; pw.value = oldPw.value = "";
    } catch (e) { status.textContent = e.message; }
  };
}
async function openLogWindow() {
  const win = newWindow("Activity Log", 600, 440);
  const body = win.querySelector(".body");
  body.innerHTML = '<pre class="term">Loading...</pre>';
  const out = body.querySelector(".term");
  async function refresh() {
    try {
      const text = await api("/api/log", "GET");
      const atBottom = Math.abs(out.scrollHeight - out.scrollTop - out.clientHeight) < 30;
      out.textContent = text || "(empty)";
      if (atBottom) out.scrollTop = out.scrollHeight;
    } catch (e) { out.textContent = "Error: " + e.message; }
  }
  await refresh();
  const timer = setInterval(refresh, 2000);
  win.addEventListener("toolkit-close", () => clearInterval(timer));
}

async function quitServer() {
  if (!confirm("Stop the toolkit dashboard?")) return;
  try { await api("/api/quit", "POST", {}); } catch (e) {}
  document.body.innerHTML = "<p style='padding:30px;color:var(--muted)'>Dashboard stopped. You can close this tab.</p>";
}

document.documentElement.dataset.sb = localStorage.getItem("sb") || "slim";

window.addEventListener("keydown", e => {
  if (!(e.ctrlKey && e.shiftKey && e.code === "Digit6")) return;
  e.preventDefault();
  fetch("/api/quit", {method:"POST", headers:{"X-Toolkit-Token":TOKEN}, keepalive:true}).catch(()=>{});
  document.body.innerHTML = "<p style='padding:30px'>Shutdown sent. If it is still running, type gui -stop in PowerShell. You can close this tab.</p>";
}, true);

function askPassword() {
  return new Promise(done => {
    const box = document.createElement("div");
    box.style.cssText = "position:fixed;inset:0;z-index:100000;background:var(--bg);display:flex;flex-direction:column;align-items:center;justify-content:center;gap:10px";
    box.innerHTML = '<h2>Power Toolkit</h2><input type="password" placeholder="Password" style="padding:8px;border-radius:8px"><button class="action">Open</button><p></p><p class="hint">There is no password reset. Everything is local.</p>';
    const input = box.querySelector("input"), msg = box.querySelector("p");
    const go = async () => {
      try { TOKEN = (await api("/api/login", "POST", {password: input.value})).token; box.remove(); done(); }
      catch (e) { msg.textContent = e.message; }
    };
    box.querySelector("button").onclick = go;
    input.onkeydown = e => { if (e.key === "Enter") go(); };
    document.body.appendChild(box);
    input.focus();
  });
}

function popOut() {
  if (!window.open("/", "_blank", "popup,width=1200,height=800")) return;
  desktop.querySelectorAll(".win").forEach(w => w.dispatchEvent(new Event("toolkit-close")));
  document.body.innerHTML = "<p style='padding:30px'>The dashboard moved to its own window. You can close this tab.</p>";
}

async function init() {
  const k = new URLSearchParams(location.search).get("k");
  if (k) { history.replaceState(null, "", "/"); TOKEN = ""; }
  const listEl = document.getElementById("toolList");
  let tools;
  try { tools = [].concat(await api("/api/tools")); }
  catch (e) {
    try { TOKEN = (await api("/api/login", "POST", {k})).token; }
    catch (err) {
      if (err.message !== "password") { listEl.textContent = "Not signed in. Use the desktop icon or type gui in PowerShell."; return; }
      await askPassword();
    }
    tools = [].concat(await api("/api/tools"));
  }
  sessionStorage.setItem("ptk", TOKEN);
  tools.sort((a, b) => a.Name.localeCompare(b.Name)).forEach(t => {
    const b = document.createElement("button"); b.className = "toolbtn"; b.textContent = t.Name;
    b.onclick = () => openTool(t);
    listEl.appendChild(b);
  });
}
init();
</script>
</body>
</html>
'@

# ------------------------------------------------------------
# HTTP helpers (synchronous requests only; streaming uses the worker above)
# ------------------------------------------------------------
function Send-Bytes($context, [int]$status, [string]$type, [byte[]]$bytes) {
    $context.Response.StatusCode = $status
    $context.Response.ContentType = $type
    $context.Response.ContentLength64 = $bytes.Length
    $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $context.Response.OutputStream.Close()
}
function Send-Text($context, $status, $text, $type = 'text/plain; charset=utf-8') {
    Send-Bytes $context $status $type ([Text.Encoding]::UTF8.GetBytes($text))
}
function Send-Json($context, $obj, $status = 200) {
    Send-Text $context $status (ConvertTo-Json $obj -Depth 8 -Compress) 'application/json; charset=utf-8'
}
function Read-Body($context) {
    $r = New-Object IO.StreamReader($context.Request.InputStream, $context.Request.ContentEncoding)
    $s = $r.ReadToEnd(); $r.Close(); $s
}
function Test-Token($context) { $context.Request.Headers['X-Toolkit-Token'] -ceq $Token }

function Get-Page {
    $theme = Get-Theme
    $html = $pageTemplate
    foreach ($k in 'bg', 'panel', 'panel2', 'text', 'muted', 'accent', 'danger') {
        $html = $html.Replace("__$($k.ToUpper())__", "$($theme.$k)")
    }
    $html
}

# ------------------------------------------------------------
# Server loop. Streaming requests run in their own runspace so they never block this loop.
# ------------------------------------------------------------
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$ListenPort/")
try { $listener.Start() } catch { return }

@{ Pid = $PID; Port = $ListenPort; Token = (Protect-Token $Token) } | ConvertTo-Json | Set-Content -Path $lockFile -Encoding UTF8
Add-Log 'server' 'started'

$running = $true
$tickets = @{}
$toolsById = Get-Tools
while ($running -and $listener.IsListening) {
    $context = $null
    try { $context = $listener.GetContext() } catch { break }

    $path = $context.Request.Url.AbsolutePath
    $method = $context.Request.HttpMethod

    try {
        # Only the empty page and the one-time sign-in work without the token
        if ($method -eq 'GET' -and $path -eq '/') {
            Send-Text $context 200 (Get-Page) 'text/html; charset=utf-8'
        }
        elseif ($method -eq 'POST' -and $path -eq '/api/login') {
            $b = (Read-Body $context) | ConvertFrom-Json
            $k = "$($b.k)"
            if (Test-Path $passFile) {
                if (-not $b.password) { Send-Text $context 401 'password' }
                elseif ((Get-Date) -lt $nextTry) { Send-Text $context 429 'Wait a few seconds, then try again.' }
                elseif ([string]$b.password -ceq [Text.Encoding]::UTF8.GetString((Get-LogKey))) { Send-Json $context @{ token = $Token } }
                else { $nextTry = (Get-Date).AddSeconds(3); Send-Text $context 403 'Wrong password.' }
            }
            elseif ($k -and $tickets.ContainsKey($k) -and $tickets[$k] -gt (Get-Date)) { $tickets.Remove($k); Send-Json $context @{ token = $Token } }
            else { Send-Text $context 403 'forbidden' }
        }
        elseif (-not (Test-Token $context)) { Send-Text $context 403 'forbidden' }
        else {
            $req = if ($method -eq 'POST') { (Read-Body $context) | ConvertFrom-Json }
            switch ("$method $path") {
                'POST /api/ticket' {
                    $k = [guid]::NewGuid().ToString('N')
                    $tickets[$k] = (Get-Date).AddSeconds(60)
                    Send-Json $context @{ k = $k }
                }
                'GET /api/tools' {
                    $toolsById = Get-Tools
                    Send-Text $context 200 (ConvertTo-Json -InputObject @($toolsById.Values) -Depth 5 -Compress) 'application/json'
                }
                'POST /api/run' {
                    $tool = $toolsById[[string]$req.tool]
                    if (-not $tool -or -not $req.sid) { Send-Text $context 400 'unknown tool'; break }
                    Add-Log 'run' "$($tool.Id) $($req.args)"
                    $a = @(Split-Args $tool.FixedArgs) + @(Split-Args $req.args)
                    $csv = $null
                    if ($tool.Mode -eq 'filescan') {
                        if ($a.Count -eq 0) { $a = @('*') }
                        $csv = Join-Path ([IO.Path]::GetTempPath()) "ptk-$([guid]::NewGuid().ToString('N')).csv"
                        $a += '-o', $csv
                    }
                    $quoted = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $ToolsDir "$($tool.Id).ps1")`"")
                    foreach ($v in $a) { if ($v -match '[\s"]') { $quoted += '"' + ($v -replace '"', '""') + '"' } else { $quoted += $v } }
                    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
                    $psWorker = [powershell]::Create(); $psWorker.Runspace = $rs
                    [void]$psWorker.AddScript($streamWorkerSB).AddArgument($context).AddArgument($quoted -join ' ').AddArgument([string]$req.sid).AddArgument($procs).AddArgument($csv)
                    $streamWorkers.Add([PSCustomObject]@{ PS = $psWorker; RS = $rs; Handle = $psWorker.BeginInvoke() })
                }
                'POST /api/theme' { Add-Log 'theme' 'changed'; Save-Theme (ConvertTo-Json $req); Send-Json $context @{ ok = $true } }
                'POST /api/password' {
                    if ((Test-Path $passFile) -and [string]$req.old -cne [Text.Encoding]::UTF8.GetString((Get-LogKey))) { Send-Text $context 403 'Current password is wrong.'; break }
                    Set-LogPassword ([string]$req.password); Add-Log 'password' 'changed'; Send-Json $context @{ ok = $true }
                }
                'GET /api/log' { Send-Text $context 200 (@(Read-Log) -join "`n") }
                'POST /api/open' {
                    Add-Log 'open' "$($req.path)"
                    if ($req.path -and (Test-Path -LiteralPath $req.path)) { Start-Process explorer.exe -ArgumentList "/select,`"$($req.path)`"" }
                    Send-Json $context @{ ok = $true }
                }
                'POST /api/input' {
                    $p = $null
                    if ($procs.TryGetValue([string]$req.sid, [ref]$p) -and -not $p.HasExited) {
                        $p.StandardInput.WriteLine($req.text); $p.StandardInput.Flush(); Send-Json $context @{ ok = $true }
                    }
                    else { Send-Text $context 409 'That session has ended.' }
                }
                'POST /api/kill' {
                    $p = $null
                    if ($procs.TryGetValue([string]$req.sid, [ref]$p) -and -not $p.HasExited) { & taskkill.exe /PID $p.Id /T /F 2>$null | Out-Null }
                    Send-Json $context @{ ok = $true }
                }
                'POST /api/quit' { Add-Log 'server' 'stopped'; Send-Json $context @{ ok = $true }; $running = $false }
                default { Send-Text $context 404 'not found' }
            }
        }
    }
    catch {
        try { Send-Text $context 500 "error: $($_.Exception.Message)" } catch { }
    }

    # Clean up finished stream workers so they don't pile up
    for ($i = $streamWorkers.Count - 1; $i -ge 0; $i--) {
        $w = $streamWorkers[$i]
        if ($w.PS.InvocationStateInfo.State -in 'Completed', 'Failed', 'Stopped') {
            try { $w.PS.EndInvoke($w.Handle) } catch { }
            $w.PS.Dispose(); $w.RS.Close(); $w.RS.Dispose()
            $streamWorkers.RemoveAt($i)
        }
    }
}

foreach ($kv in $procs) { try { if (-not $kv.Value.HasExited) { & taskkill.exe /PID $kv.Value.Id /T /F 2>$null | Out-Null } } catch { } }
foreach ($w in $streamWorkers) { try { $w.PS.Stop(); $w.PS.Dispose(); $w.RS.Close(); $w.RS.Dispose() } catch { } }
$listener.Stop()
Remove-Item $lockFile -Force -ErrorAction SilentlyContinue