<#
================================================================================
  Section 4 ESP32 workshop bootstrap  (one grand repo: pi_cake + fractal)
  Course: 114-2-SSPfR Section 4 (ESP32 competition)

  Gets a messy Windows laptop ready for BOTH assignments, into an ASCII-safe C:\dev:
    1. uv  -> Python 3.12        (NOT 3.8 -- esptool 5.3.0 needs Python >=3.10)
    2. git (winget Git.Git, PortableGit fallback)
    3. clone the grand repo      (one repo: pi_cake/ + fractal/)
    4. per-subdir venv (named 'venv') + deps from each requirements.txt + import smoke
    5. CH340 / CP210x USB-serial driver  (auto-install, elevated; guided fallback)
    6. PlatformIO platform pre-warm + ESP32 build smoke test (real cross-compile)

  Out of scope (by design): host g++/cmake. PlatformIO ships its own xtensa
  cross-compiler, so no host C++ toolchain is installed.

  Design notes for the TA:
    - Invoke-Logged is the SOURCE OF TRUTH: every external tool runs through it, output
      streamed live to console AND appended to the UTF-8 log, exit code captured.
    - Pre-flight PROBES (deterministic) print first; read them before anything else.
    - NO Set-StrictMode on purpose: every phase is try/caught so one failure never aborts
      the rest. We favor "always finishes and reports" over "fails fast".
    - Re-runnable with no flags: each step verifies first and only installs if missing.
    - Pinned package lists are INLINE (here) so the script also works when piped via
      stdin (run.bat's GPO fallback), where $PSScriptRoot is unavailable.

  Launch via run.bat (handles ExecutionPolicy + GPO). Manual:
     powershell -NoProfile -ExecutionPolicy Bypass -File setup.ps1
  Useful flags: -SkipDrivers  -SkipClone  -PatchRenderPort
================================================================================
#>
[CmdletBinding()]
param(
    [string]$GrandRepoUrl   = 'https://github.com/CG-AA/codpy-s4-grand.git',
    [string]$PythonVersion  = '3.12',
    [string]$DevRoot        = 'C:\dev',
    [string]$GrandDirName   = 'codpy-s4-grand',    # clone target folder under C:\dev
    # USB-serial driver packages. Prefer files staged under .\drivers\ ; else download these.
    # >>> VERIFY ONCE PER COHORT <<<  (CP210x URL is the stable SiLabs one; CH340 changes -- stage it locally if you can.)
    [string]$Cp210xUrl      = 'https://www.silabs.com/documents/public/software/CP210x_Universal_Windows_Driver.zip',
    [string]$Ch340Url       = 'https://www.wch-ic.com/downloads/file/65.html',
    [switch]$SkipDrivers,
    [switch]$SkipClone,
    [switch]$PatchRenderPort
)

$ScriptVersion   = '2.0.0'
$UvInstallUrl    = 'https://astral.sh/uv/install.ps1'
$PortableGitUrl  = 'https://github.com/git-for-windows/git/releases/download/v2.54.0.windows.1/PortableGit-2.54.0-64-bit.7z.exe'

# ESP32 USB-UART chips the judge / BurnerHub detect by VID/PID (kept in sync with _BurnerHub.py)
$SupportedVids = @('1A86','10C4','0403','303A')   # CH340, CP210x, FTDI, Espressif-native

# Inline PINNED dependency sets - FALLBACK only (used if a subdir's requirements.txt is missing).
# Authoritative source is each subdir's requirements.txt in the grand repo.
$JudgePkgs   = @('platformio==6.1.19','esptool==5.3.0','pyserial==3.5')
$FractalPkgs = @('platformio==6.1.19','pyserial==3.5','pygame==2.6.1')   # no esptool: fractal has no MAC probe

$OrigTemp = $env:TEMP                          # captured BEFORE we redirect TEMP, so run.bat's %TEMP% matches
$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'    # huge speed-up for Invoke-WebRequest
$script:ExitCode       = 0
$script:VerboseOn      = ($VerbosePreference -ne 'SilentlyContinue')
$script:LogWriter      = $null
$script:Summary        = New-Object System.Collections.Generic.List[object]
$script:PrependPaths   = New-Object System.Collections.Generic.List[string]
$script:NextSteps      = New-Object System.Collections.Generic.List[string]

# ===========================================================================
# Helpers  (engine reused from the original codpy-S4-setup bootstrap)
# ===========================================================================
function Write-SetupLog {
    param(
        [ValidateSet('STEP','INFO','OK','WARN','ERROR','DEBUG','CMD','OUT')]
        [string]$Level = 'INFO',
        [string]$Message = ''
    )
    $line = ('[{0}] [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message)
    if ($Level -eq 'DEBUG' -and -not $script:VerboseOn) {
        if ($script:LogWriter) { $script:LogWriter.WriteLine($line) }   # file only
        return
    }
    $color = switch ($Level) {
        'STEP'  { 'Cyan' }   'OK'   { 'Green' }    'WARN' { 'Yellow' }
        'ERROR' { 'Red' }    'CMD'  { 'Gray' }     'OUT'  { 'DarkGray' }
        'DEBUG' { 'DarkGray' } default { 'White' }
    }
    Write-Host $line -ForegroundColor $color
    if ($script:LogWriter) { $script:LogWriter.WriteLine($line) }
}

function Write-Step { param([string]$m) Write-SetupLog STEP ''; Write-SetupLog STEP ('==== ' + $m + ' ====') }

function Invoke-Logged {
    # Run an external command; stream stdout+stderr live to console & log; capture exit code.
    param(
        [Parameter(Mandatory=$true)][string]$Exe,
        [string[]]$Arguments = @(),
        [string]$WorkDir
    )
    Write-SetupLog CMD ('> {0} {1}' -f $Exe, ($Arguments -join ' '))
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $pushed = $false
    if ($WorkDir) {
        try { Push-Location -LiteralPath $WorkDir -ErrorAction Stop; $pushed = $true }
        catch { Write-SetupLog ERROR "work dir not found: $WorkDir"; return [pscustomobject]@{ ExitCode = -1; Seconds = 0 } }
    }
    $code = -1
    $savedEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $Exe @Arguments 2>&1 | ForEach-Object {
            $t = if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.ToString() } else { [string]$_ }
            $t = $t.TrimEnd("`r","`n")
            if ($t.Trim().Length) { Write-SetupLog OUT $t }
        }
        $code = $LASTEXITCODE
        if ($null -eq $code) { $code = 0 }
    }
    catch {
        Write-SetupLog ERROR ("could not run '{0}': {1}" -f $Exe, $_.Exception.Message)
        $code = -1
    }
    finally {
        $ErrorActionPreference = $savedEap
        if ($pushed) { Pop-Location }
        $sw.Stop()
    }
    Write-SetupLog INFO ('(exit={0}, {1:N1}s)' -f $code, $sw.Elapsed.TotalSeconds)
    return [pscustomobject]@{ ExitCode = $code; Seconds = $sw.Elapsed.TotalSeconds }
}

function Refresh-Path {
    # Rebuild $env:Path from the registry (Machine+User), de-duplicated, our dirs first.
    $m = [Environment]::GetEnvironmentVariable('Path','Machine')
    $u = [Environment]::GetEnvironmentVariable('Path','User')
    $all = New-Object System.Collections.Generic.List[string]
    foreach ($d in $script:PrependPaths) { if ($d -and ($all -notcontains $d)) { $all.Add($d) } }
    foreach ($seg in (("$m;$u") -split ';')) {
        $s = $seg.Trim()
        if ($s -and ($all -notcontains $s)) { $all.Add($s) }
    }
    $env:Path = ($all -join ';')
}

function Add-Prepend { param([string]$d) if ($d -and ($script:PrependPaths -notcontains $d)) { $script:PrependPaths.Add($d) } }

function Add-UserPath {
    # Persist $d to the User PATH (once) and refresh this session immediately.
    param([string]$d)
    if (-not $d) { return }
    Add-Prepend $d
    $u = [Environment]::GetEnvironmentVariable('Path','User'); if ($null -eq $u) { $u = '' }
    $has = $false
    foreach ($seg in ($u -split ';')) { if ($seg.Trim() -ieq $d) { $has = $true; break } }
    if (-not $has) {
        $newU = if ($u.TrimEnd(';').Length) { ($u.TrimEnd(';') + ';' + $d) } else { $d }
        try { [Environment]::SetEnvironmentVariable('Path', $newU, 'User'); Write-SetupLog OK "persisted to user PATH: $d" }
        catch { Write-SetupLog WARN "could not persist PATH ($d): $($_.Exception.Message)" }
    }
    Refresh-Path
}

function Set-UserEnv {
    # Persist an env var to the User scope and apply to this session.
    param([string]$Name,[string]$Value)
    try { [Environment]::SetEnvironmentVariable($Name, $Value, 'User') } catch { Write-SetupLog WARN "could not persist $Name : $($_.Exception.Message)" }
    Set-Item -Path ("Env:" + $Name) -Value $Value
}

function Get-File {
    param([string]$Url,[string]$OutFile)
    Write-SetupLog INFO "downloading: $Url"
    Write-SetupLog DEBUG "  -> $OutFile"
    try {
        Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing -ErrorAction Stop
        Write-SetupLog OK ('downloaded {0:N1} MB' -f ((Get-Item $OutFile).Length / 1MB))
        return $true
    }
    catch {
        Write-SetupLog ERROR "download failed: $($_.Exception.Message)"
        Write-SetupLog ERROR "  -> network/proxy/SmartScreen? check the proxy + TLS probe lines above."
        return $false
    }
}

function Add-Result { param([string]$Step,[string]$Status,[string]$Detail='') $script:Summary.Add([pscustomobject]@{ Step=$Step; Status=$Status; Detail=$Detail }) }

function Test-Writable {
    param([string]$d)
    try {
        New-Item -ItemType Directory -Force -Path $d -ErrorAction Stop | Out-Null
        $probe = Join-Path $d ('.w_' + [System.IO.Path]::GetRandomFileName())
        Set-Content -LiteralPath $probe -Value 'x' -ErrorAction Stop
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        return $true
    } catch { return $false }
}

function Get-SupportedSerial {
    # Enumerate present USB-serial devices matching our VID whitelist.
    # Returns objects: Vid, Friendly, Status, Com (COMn or $null), Problem (bool: present but no driver).
    $out = New-Object System.Collections.Generic.List[object]
    try {
        $devs = Get-PnpDevice -PresentOnly -ErrorAction Stop |
                Where-Object { $_.InstanceId -match 'VID_([0-9A-Fa-f]{4})' -and ($SupportedVids -contains ($Matches[1].ToUpper())) }
        foreach ($d in $devs) {
            $vid = if ($d.InstanceId -match 'VID_([0-9A-Fa-f]{4})') { $Matches[1].ToUpper() } else { '????' }
            $com = $null
            if ($d.FriendlyName -match '\((COM\d+)\)') { $com = $Matches[1] }
            # problem code 28 = drivers not installed
            $prob = $false
            try { if (($d | Get-PnpDeviceProperty -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop).Data -eq 28) { $prob = $true } } catch {}
            if (-not $com -and $d.Status -ne 'OK') { $prob = $true }
            $out.Add([pscustomobject]@{ Vid=$vid; Friendly=$d.FriendlyName; Status=$d.Status; Com=$com; Problem=$prob })
        }
    } catch { Write-SetupLog DEBUG "Get-PnpDevice unavailable: $($_.Exception.Message)" }
    return $out
}

# ===========================================================================
# Prelude
# ===========================================================================
# TLS 1.2 (fresh Win10 PS 5.1 defaults break https to astral.sh / silabs)
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
# UTF-8 console so CJK + tool output don't mojibake the log
try { & chcp 65001 | Out-Null } catch {}
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# Pick an ASCII, writable working root (C:\dev; fall back to the always-ASCII Public dir)
if (-not (Test-Writable $DevRoot)) {
    $alt = Join-Path $env:PUBLIC 'codpy-dev'
    $DevRoot = $alt
    [void](Test-Writable $DevRoot)
}
$GrandDir    = Join-Path $DevRoot $GrandDirName       # C:\dev\codpy-s4-grand  (the cloned grand repo)
$JudgeDir    = Join-Path $GrandDir 'pi_cake'          # subdir: capybara judge
$FractalDir  = Join-Path $GrandDir 'fractal'          # subdir: fractal demo
$JudgeVenv   = Join-Path $JudgeDir 'venv'             # 'venv' (not .venv) to match pi_cake's README + .gitignore
$FractalVenv = Join-Path $FractalDir 'venv'
$PioCoreDir  = Join-Path $DevRoot '.platformio'       # ASCII core dir, off the CJK profile
$LogDir      = Join-Path $DevRoot 'codpy-setup-logs'
$DownloadDir = Join-Path $DevRoot '_downloads'
$TmpDir      = Join-Path $DevRoot 'tmp'
foreach ($d in @($LogDir,$DownloadDir,$TmpDir,$PioCoreDir,(Join-Path $DevRoot 'uv\cache'),(Join-Path $DevRoot 'uv\python'),(Join-Path $DevRoot 'uv\tools'))) {
    New-Item -ItemType Directory -Force -Path $d -ErrorAction SilentlyContinue | Out-Null
}

# Redirect tool caches/temp OFF the (possibly CJK) user profile onto ASCII C:\dev
$env:UV_CACHE_DIR          = Join-Path $DevRoot 'uv\cache'
$env:UV_PYTHON_INSTALL_DIR = Join-Path $DevRoot 'uv\python'
$env:UV_TOOL_DIR           = Join-Path $DevRoot 'uv\tools'
$env:TMP  = $TmpDir
$env:TEMP = $TmpDir
# PlatformIO core dir: ASCII, shared by both venvs; persist so later judge/render runs reuse the warmed platform.
Set-UserEnv 'PLATFORMIO_CORE_DIR' $PioCoreDir

# Open the authoritative log (UTF-8, no BOM)
$Stamp   = Get-Date -Format 'yyyyMMdd-HHmmss'
$LogFile = Join-Path $LogDir "setup_$Stamp.log"
try {
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $script:LogWriter = New-Object System.IO.StreamWriter($LogFile, $true, $utf8)
    $script:LogWriter.AutoFlush = $true
} catch { Write-Host "WARN: could not open log file $LogFile : $($_.Exception.Message)" -ForegroundColor Yellow }

# Crash-net only (secondary). Primary capture is Invoke-Logged + the StreamWriter above.
$TranscriptFile = Join-Path $LogDir "setup_${Stamp}_transcript.log"
try { Start-Transcript -Path $TranscriptFile -ErrorAction Stop | Out-Null } catch { Write-SetupLog DEBUG "transcript unavailable: $($_.Exception.Message)" }

# Tell run.bat that the script actually started (distinguishes GPO-block from a phase failure).
try { New-Item -ItemType File -Force -Path (Join-Path $OrigTemp 'codpy_setup_started.flag') -ErrorAction SilentlyContinue | Out-Null } catch {}

# ===========================================================================
# Probes
# ===========================================================================
function Invoke-Probes {
    Write-Step 'PRE-FLIGHT PROBES (read these first)'
    try { $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop; Write-SetupLog INFO ('OS: {0} (build {1})' -f $os.Caption, $os.BuildNumber) } catch { Write-SetupLog WARN 'could not read OS info' }
    $arch = $env:PROCESSOR_ARCHITECTURE
    Write-SetupLog INFO "Arch: $arch"
    if ($arch -eq 'ARM64') { Write-SetupLog WARN 'ARM64: x86_64 Python/tools run under emulation (works, just slower).' }
    Write-SetupLog INFO ('PowerShell: {0}   Culture: {1}' -f $PSVersionTable.PSVersion, (Get-Culture).Name)
    try { $script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator); Write-SetupLog INFO "Admin: $script:IsAdmin (only the driver step needs it)" } catch { $script:IsAdmin = $false }

    $script:NonAscii = ($env:USERPROFILE -match '[^\x00-\x7F]') -or ($env:USERNAME -match '[^\x00-\x7F]')
    if ($script:NonAscii) { Write-SetupLog WARN "Non-ASCII profile ('$env:USERNAME'): caches/temp/PlatformIO redirected to ASCII '$DevRoot'." }
    else { Write-SetupLog INFO 'User profile path is ASCII.' }
    Write-SetupLog INFO "Working root: $DevRoot   Log: $LogFile"

    try { $free = (Get-PSDrive C -ErrorAction Stop).Free; Write-SetupLog INFO ('Free on C: {0:N1} GB' -f ($free/1GB)); if ($free -lt 3GB) { Write-SetupLog WARN 'Under 3 GB free on C: - Python + venvs + the ESP32 toolchain may not fit.' } } catch {}

    $script:HasWinget = $null -ne (Get-Command winget -ErrorAction SilentlyContinue)
    if ($script:HasWinget) { Write-SetupLog INFO 'winget present.' } else { Write-SetupLog WARN 'winget absent -> git will use the PortableGit fallback.' }

    # Junk inventory: pre-existing tools that could shadow our venvs / confuse the student.
    foreach ($t in 'python','py','git','pio','platformio') {
        $cmds = @(Get-Command $t -All -ErrorAction SilentlyContinue)
        if ($cmds.Count) { foreach ($c in $cmds) { Write-SetupLog INFO ('junk-inventory: {0,-10} -> {1}' -f $t, $c.Source) } }
        else { Write-SetupLog DEBUG "no $t on PATH yet" }
    }
    try {
        foreach ($p in (Get-ExecutionPolicy -List)) {
            Write-SetupLog INFO ('ExecPolicy {0,-14} = {1}' -f $p.Scope, $p.ExecutionPolicy)
            if (($p.Scope -eq 'MachinePolicy' -or $p.Scope -eq 'UserPolicy') -and ($p.ExecutionPolicy -ne 'Undefined' -and $p.ExecutionPolicy -ne 'Bypass' -and $p.ExecutionPolicy -ne 'Unrestricted')) {
                Write-SetupLog WARN "GPO-enforced policy ($($p.ExecutionPolicy)) can override -ExecutionPolicy Bypass; run.bat retries via stdin."
            }
        }
    } catch {}
    if ($env:OneDrive) { Write-SetupLog INFO "OneDrive active ($env:OneDrive) - work dir is off OneDrive, good." }
    if ($env:HTTP_PROXY -or $env:HTTPS_PROXY) { Write-SetupLog INFO "Proxy: HTTP_PROXY=$env:HTTP_PROXY HTTPS_PROXY=$env:HTTPS_PROXY" }

    # USB-serial inventory (the #1 ESP32 failure: no driver -> no COM port)
    $ser = Get-SupportedSerial
    if ($ser.Count -eq 0) { Write-SetupLog INFO 'USB-serial: no supported ESP32 adapter detected yet (plug a board in, or the driver is missing).' }
    foreach ($s in $ser) {
        if ($s.Com) { Write-SetupLog OK   ("USB-serial: {0}  [{1}]  VID_{2}" -f $s.Com, $s.Friendly, $s.Vid) }
        elseif ($s.Problem) { Write-SetupLog WARN ("USB-serial: VID_{0} present but NO driver/COM port ({1}) -> step 5 will install it." -f $s.Vid, $s.Friendly) }
        else { Write-SetupLog INFO ("USB-serial: VID_{0} present ({1}), status {2}" -f $s.Vid, $s.Friendly, $s.Status) }
    }
    Write-SetupLog INFO 'Expect ONE Defender/SmartScreen prompt per download - click "More info -> Run anyway".'
}

# ===========================================================================
# Step helpers
# ===========================================================================
function Install-RepoVenv {
    param([string]$Name,[string]$RepoDir,[string]$Venv,[string[]]$Pkgs,[string[]]$Imports)
    if (-not (Test-Path $RepoDir)) { throw "$Name dir missing at $RepoDir (clone step must succeed first)" }
    $vpy = Join-Path $Venv 'Scripts\python.exe'
    if (-not (Test-Path $vpy)) {
        $r = Invoke-Logged -Exe 'uv' -Arguments @('venv','--python',$PythonVersion,$Venv)
        if ($r.ExitCode -ne 0) { throw "uv venv failed for $Name" }
    } else { Write-SetupLog INFO "$Name venv already exists: $Venv" }
    # Authoritative deps = the subdir's requirements.txt; inline pins are the fallback.
    $reqFile = Join-Path $RepoDir 'requirements.txt'
    if (Test-Path $reqFile) {
        Write-SetupLog INFO "$Name deps from $reqFile"
        $r = Invoke-Logged -Exe 'uv' -Arguments @('pip','install','--python',$Venv,'-r',$reqFile)
    } else {
        Write-SetupLog WARN "$Name has no requirements.txt; using inline fallback pins"
        $r = Invoke-Logged -Exe 'uv' -Arguments (@('pip','install','--python',$Venv) + $Pkgs)
    }
    if ($r.ExitCode -ne 0) { throw "pip install failed for $Name" }
    $impExpr = ($Imports -join ', ')
    $chk = Invoke-Logged -Exe $vpy -Arguments @('-c',"import $impExpr; print('imports ok: $impExpr')")
    if ($chk.ExitCode -ne 0) { Write-SetupLog WARN "$Name import smoke failed ($impExpr) - the build smoke test may still pass." }
    return $vpy
}

function Find-FirstPioProject {
    # Return the first dir under $root that has platformio.ini, preferring $prefer if present.
    param([string]$root,[string]$prefer)
    if ($prefer -and (Test-Path (Join-Path $prefer 'platformio.ini'))) { return $prefer }
    if (-not (Test-Path $root)) { return $null }
    $hit = Get-ChildItem -Path $root -Recurse -Filter 'platformio.ini' -ErrorAction SilentlyContinue |
           Where-Object { $_.FullName -notmatch '\\.pio\\' } | Select-Object -First 1
    if ($hit) { return Split-Path $hit.FullName -Parent }
    return $null
}

function Invoke-DriverInstall {
    # Locate driver INFs (bundled .\drivers\ first, else download+extract), then pnputil /add-driver.
    # Needs admin: if not elevated, run the pnputil batch in an elevated child (one UAC prompt).
    $infs = New-Object System.Collections.Generic.List[string]
    $bundle = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'drivers' } else { $null }

    # 1) bundled INFs (offline-friendly: TA stages them next to setup.ps1)
    if ($bundle -and (Test-Path $bundle)) {
        Get-ChildItem -Path $bundle -Recurse -Filter '*.inf' -ErrorAction SilentlyContinue |
            ForEach-Object { $infs.Add($_.FullName) }
        if ($infs.Count) { Write-SetupLog INFO ("using {0} bundled driver INF(s) from {1}" -f $infs.Count, $bundle) }
    }

    # 2) CP210x download (stable SiLabs zip) if nothing bundled
    if ($infs.Count -eq 0) {
        $cpZip = Join-Path $DownloadDir 'cp210x.zip'
        $cpDir = Join-Path $DownloadDir 'cp210x'
        if (Get-File $Cp210xUrl $cpZip) {
            try {
                if (Test-Path $cpDir) { Remove-Item $cpDir -Recurse -Force -ErrorAction SilentlyContinue }
                Expand-Archive -LiteralPath $cpZip -DestinationPath $cpDir -Force
                Get-ChildItem -Path $cpDir -Recurse -Filter '*.inf' -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match 'silabser|CP210x' } | ForEach-Object { $infs.Add($_.FullName) }
            } catch { Write-SetupLog WARN "CP210x extract failed: $($_.Exception.Message)" }
        }
        # CH340: WCH's link is often an HTML page, not a direct zip -> guided fallback rather than guess.
        Write-SetupLog WARN "CH340 (WCH) driver is not auto-downloaded reliably. If your board is a CH340 and has no COM port, stage CH341SER under .\drivers\ or install from $Ch340Url"
    }

    if ($infs.Count -eq 0) { Write-SetupLog WARN 'no driver INF found to install (bundle some under .\drivers\ for offline install).'; return $false }

    # Build an elevated batch of pnputil installs; capture result to a flag file.
    $resFlag = Join-Path $DownloadDir 'driver_install.result'
    if (Test-Path $resFlag) { Remove-Item $resFlag -Force -ErrorAction SilentlyContinue }
    $cmds = ($infs | ForEach-Object { "pnputil /add-driver `"$_`" /install" }) -join '; '
    $inner = "$cmds; Set-Content -LiteralPath '$resFlag' -Value `$LASTEXITCODE"

    try {
        if ($script:IsAdmin) {
            Write-SetupLog INFO 'installing driver(s) via pnputil (already elevated)...'
            foreach ($inf in $infs) { $null = Invoke-Logged -Exe 'pnputil' -Arguments @('/add-driver',$inf,'/install') }
        } else {
            Write-SetupLog INFO 'requesting elevation (UAC) to install the USB-serial driver...'
            Start-Process -FilePath 'powershell.exe' -Verb RunAs -Wait `
                -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-Command', $inner) -ErrorAction Stop
        }
        Write-SetupLog OK 'driver install attempted (pnputil).'
        return $true
    } catch {
        Write-SetupLog WARN "elevation declined or pnputil failed: $($_.Exception.Message)"
        Write-SetupLog WARN "GUIDED FALLBACK: install the driver manually, then re-run. CP210x: $Cp210xUrl  |  CH340: $Ch340Url"
        try { Start-Process $Cp210xUrl; Start-Process $Ch340Url } catch {}
        return $false
    }
}

# ===========================================================================
# Main
# ===========================================================================
try {
    Write-Step "Section 4 ESP32 workshop setup  v$ScriptVersion"
    Write-SetupLog INFO ('started {0} on {1} as {2}' -f (Get-Date), $env:COMPUTERNAME, $env:USERNAME)
    Write-SetupLog INFO "grand repo:   $GrandRepoUrl"
    Write-SetupLog INFO "clone target: $GrandDir  (pi_cake + fractal)"

    Invoke-Probes
    Refresh-Path

    # ---- STEP 1: uv + Python ------------------------------------------------
    Write-Step "STEP 1/6: uv + Python $PythonVersion"
    try {
        if (-not (Get-Command uv -ErrorAction SilentlyContinue)) {
            $uvInstaller = Join-Path $DownloadDir 'uv-install.ps1'
            if (Get-File $UvInstallUrl $uvInstaller) {
                Write-SetupLog INFO 'running uv installer (output captured)...'
                $savedEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
                & $uvInstaller *>&1 | ForEach-Object {
                    $t = if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.ToString() } else { [string]$_ }
                    if ($t.Trim().Length) { Write-SetupLog OUT $t.TrimEnd("`r","`n") }
                }
                $ErrorActionPreference = $savedEap
            }
            Add-UserPath (Join-Path $env:USERPROFILE '.local\bin')
            Refresh-Path
        } else {
            Write-SetupLog INFO ('uv already present: {0}' -f (Get-Command uv).Source)
        }
        $r = Invoke-Logged -Exe 'uv' -Arguments @('--version')
        if ($r.ExitCode -ne 0) { throw 'uv not runnable after install' }
        $null = Invoke-Logged -Exe 'uv' -Arguments @('python','install',$PythonVersion)
        Add-Result 'uv + Python' 'PASS' "uv ok; Python $PythonVersion installed"
        Write-SetupLog OK 'STEP 1 complete'
    } catch { Add-Result 'uv + Python' 'FAIL' $_.Exception.Message; Write-SetupLog ERROR "STEP 1 failed: $($_.Exception.Message)" }

    # ---- STEP 2: git --------------------------------------------------------
    Write-Step 'STEP 2/6: git'
    try {
        if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
            $installed = $false
            if ($script:HasWinget) {
                $r = Invoke-Logged -Exe 'winget' -Arguments @('install','--id','Git.Git','-e','--source','winget','--accept-source-agreements','--accept-package-agreements','--scope','user')
                Refresh-Path
                if ($r.ExitCode -eq 0 -and (Get-Command git -ErrorAction SilentlyContinue)) { $installed = $true }
                else { Write-SetupLog WARN "winget git install did not yield a usable git (exit $($r.ExitCode)); trying PortableGit" }
            }
            if (-not $installed -and -not (Get-Command git -ErrorAction SilentlyContinue)) {
                Write-SetupLog INFO 'falling back to PortableGit (no admin needed)'
                $pg = Join-Path $DownloadDir 'PortableGit.7z.exe'
                if (Get-File $PortableGitUrl $pg) {
                    $pgDir = Join-Path $DevRoot 'PortableGit'
                    if (Test-Path $pgDir) { try { Remove-Item $pgDir -Recurse -Force -ErrorAction Stop } catch {} }
                    $null = Invoke-Logged -Exe $pg -Arguments @("-o$pgDir","-y")   # 7-Zip SFX silent extract
                    Add-UserPath (Join-Path $pgDir 'cmd')
                }
            }
            Refresh-Path
        } else {
            Write-SetupLog INFO ('git already present: {0}' -f (Get-Command git).Source)
        }
        $r = Invoke-Logged -Exe 'git' -Arguments @('--version')
        if ($r.ExitCode -ne 0) { throw 'git not runnable' }
        Add-Result 'git' 'PASS' ((Get-Command git).Source)
        Write-SetupLog OK 'STEP 2 complete'
    } catch { Add-Result 'git' 'FAIL' $_.Exception.Message; Write-SetupLog ERROR "STEP 2 failed: $($_.Exception.Message)" }

    # ---- STEP 3: clone the grand repo --------------------------------------
    Write-Step 'STEP 3/6: clone the grand repo (pi_cake + fractal)'
    if ($SkipClone) {
        Write-SetupLog INFO '-SkipClone set; skipping clone (using whatever is at $GrandDir).'
        Add-Result 'clone repo' 'SKIP' 'user requested skip'
    } else {
        try {
            Refresh-Path
            if ($GrandRepoUrl -match '<your-org>') { Write-SetupLog WARN 'GrandRepoUrl is still the placeholder - pass -GrandRepoUrl <url> or edit setup.ps1.' }
            if (Test-Path (Join-Path $GrandDir '.git')) {
                Write-SetupLog INFO "grand repo already at $GrandDir; pulling latest"
                $r = Invoke-Logged -Exe 'git' -Arguments @('-C',$GrandDir,'pull','--ff-only')
                if ($r.ExitCode -ne 0) { Write-SetupLog WARN "git pull returned $($r.ExitCode); keeping working copy as-is" }
                Add-Result 'clone repo' 'PASS' 'existing checkout updated'
            } else {
                Write-SetupLog INFO "cloning $GrandRepoUrl -> $GrandDir"
                Write-SetupLog INFO '  (private repo -> a browser sign-in may pop up once via Git Credential Manager)'
                $r = Invoke-Logged -Exe 'git' -Arguments @('clone',$GrandRepoUrl,$GrandDir)
                if ($r.ExitCode -ne 0) { throw "git clone failed (auth / access / network? is -GrandRepoUrl set?) exit=$($r.ExitCode)" }
                Add-Result 'clone repo' 'PASS' $GrandDir
            }
            if (-not (Test-Path $JudgeDir))   { Write-SetupLog WARN "expected pi_cake subdir missing: $JudgeDir" }
            if (-not (Test-Path $FractalDir)) { Write-SetupLog WARN "expected fractal subdir missing: $FractalDir" }
        } catch { Add-Result 'clone repo' 'FAIL' $_.Exception.Message; Write-SetupLog ERROR "clone failed: $($_.Exception.Message)" }
        Write-SetupLog OK 'STEP 3 complete'
    }

    # ---- STEP 4: per-subdir venv + deps ------------------------------------
    Write-Step "STEP 4/6: venvs ($PythonVersion) + deps + import smoke"
    try {
        $null = Install-RepoVenv -Name 'pi_cake' -RepoDir $JudgeDir -Venv $JudgeVenv -Pkgs $JudgePkgs -Imports @('serial','esptool')
        Add-Result 'pi_cake venv + deps' 'PASS' "Python $PythonVersion"
    } catch { Add-Result 'pi_cake venv + deps' 'FAIL' $_.Exception.Message; Write-SetupLog ERROR "pi_cake venv failed: $($_.Exception.Message)" }
    try {
        $null = Install-RepoVenv -Name 'fractal' -RepoDir $FractalDir -Venv $FractalVenv -Pkgs $FractalPkgs -Imports @('serial','pygame')
        Add-Result 'fractal venv + deps' 'PASS' "Python $PythonVersion + pygame"
    } catch { Add-Result 'fractal venv + deps' 'FAIL' $_.Exception.Message; Write-SetupLog ERROR "fractal venv failed: $($_.Exception.Message)" }
    Write-SetupLog OK 'STEP 4 complete'

    # ---- STEP 5: USB-serial driver -----------------------------------------
    Write-Step 'STEP 5/6: CH340 / CP210x USB-serial driver'
    try {
        if ($SkipDrivers) {
            Write-SetupLog INFO '-SkipDrivers set; skipping.'
            Add-Result 'usb driver' 'SKIP' 'user requested skip'
        } else {
            $before = Get-SupportedSerial
            $working = @($before | Where-Object { $_.Com })
            if ($working.Count -gt 0) {
                Write-SetupLog OK ("a supported board already enumerates ({0}); driver looks OK." -f (($working | ForEach-Object { $_.Com }) -join ', '))
                Add-Result 'usb driver' 'PASS' ("already present: " + (($working | ForEach-Object { $_.Com }) -join ', '))
            } else {
                Write-SetupLog INFO 'no working supported COM port; installing driver(s) proactively (harmless if a board is just unplugged).'
                $ok = Invoke-DriverInstall
                Start-Sleep -Seconds 2
                $after = Get-SupportedSerial
                $nowWorking = @($after | Where-Object { $_.Com })
                if ($nowWorking.Count -gt 0) {
                    Write-SetupLog OK ("board now enumerates: {0}" -f (($nowWorking | ForEach-Object { $_.Com }) -join ', '))
                    Add-Result 'usb driver' 'PASS' (($nowWorking | ForEach-Object { $_.Com }) -join ', ')
                } elseif ($ok) {
                    Write-SetupLog WARN 'driver installed but no COM port yet - plug the board in (or replug) and check Device Manager.'
                    Add-Result 'usb driver' 'WARN' 'installed; no board plugged in yet'
                } else {
                    Add-Result 'usb driver' 'WARN' 'manual install needed (see guided fallback)'
                }
            }
        }
        Write-SetupLog OK 'STEP 5 complete'
    } catch { Add-Result 'usb driver' 'FAIL' $_.Exception.Message; Write-SetupLog ERROR "STEP 5 failed: $($_.Exception.Message)" }

    # ---- STEP 6: PlatformIO pre-warm + build smoke test --------------------
    Write-Step 'STEP 6/6: PlatformIO platform pre-warm + ESP32 build smoke test'
    Set-UserEnv 'PLATFORMIO_CORE_DIR' $PioCoreDir
    foreach ($t in @(
        @{ Name='pi_cake'; Venv=$JudgeVenv;   Proj=(Find-FirstPioProject -root $JudgeDir   -prefer (Join-Path $JudgeDir 'ESP32-blank')) },
        @{ Name='fractal'; Venv=$FractalVenv; Proj=(Find-FirstPioProject -root $FractalDir -prefer $FractalDir) }
    )) {
        try {
            $vpio = Join-Path $t.Venv 'Scripts\platformio.exe'
            if (-not (Test-Path $vpio)) { $vpio = Join-Path $t.Venv 'Scripts\pio.exe' }
            if (-not (Test-Path $vpio)) { throw "no pio in $($t.Name) venv (step 4 must pass)" }
            if (-not $t.Proj)           { throw "no PlatformIO project found for $($t.Name)" }
            Write-SetupLog INFO "build-only (downloads the ESP32 platform on first run, ~hundreds of MB): $($t.Proj)"
            $r = Invoke-Logged -Exe $vpio -Arguments @('run','-d',$t.Proj)   # build only, NO upload
            if ($r.ExitCode -ne 0) { throw "pio build failed (exit $($r.ExitCode))" }
            Add-Result "build $($t.Name)" 'PASS' (Split-Path $t.Proj -Leaf)
        } catch { Add-Result "build $($t.Name)" 'FAIL' $_.Exception.Message; Write-SetupLog ERROR "build smoke ($($t.Name)) failed: $($_.Exception.Message)" }
    }
    Write-SetupLog OK 'STEP 6 complete'

    # ---- Optional: patch render.py default SERIAL_PORT ----------------------
    # render.py also accepts --port, so this is just a convenience for the default.
    if ($PatchRenderPort) {
        try {
            $ser = @(Get-SupportedSerial | Where-Object { $_.Com })
            $render = Join-Path $FractalDir 'render.py'
            if (-not (Test-Path $render)) { Write-SetupLog WARN "-PatchRenderPort: render.py not found at $render" }
            elseif ($ser.Count -ne 1) { Write-SetupLog WARN "-PatchRenderPort: need exactly one supported COM port; found $($ser.Count). Use 'python render.py --port COMx' instead." }
            else {
                $com = $ser[0].Com
                $txt = Get-Content -LiteralPath $render -Raw
                $new = [regex]::Replace($txt, "(?m)^SERIAL_PORT\s*=\s*'.*?'", "SERIAL_PORT = '$com'")
                Set-Content -LiteralPath $render -Value $new -NoNewline
                Write-SetupLog OK "-PatchRenderPort: default SERIAL_PORT set to '$com' in $render"
            }
        } catch { Write-SetupLog WARN "-PatchRenderPort failed: $($_.Exception.Message)" }
    }
}
catch {
    Write-SetupLog ERROR "UNEXPECTED: $($_.Exception.Message)"
    if ($_.ScriptStackTrace) { Write-SetupLog ERROR $_.ScriptStackTrace }
}
finally {
    # ----- SUMMARY -----
    Write-SetupLog STEP ''
    Write-SetupLog STEP '================== SUMMARY =================='
    foreach ($row in $script:Summary) {
        $tag = switch ($row.Status) { 'PASS' { '[PASS]' } 'FAIL' { '[FAIL]' } 'WARN' { '[WARN]' } 'SKIP' { '[SKIP]' } default { '[ ?? ]' } }
        $col = switch ($row.Status) { 'PASS' { 'Green' } 'FAIL' { 'Red' } 'WARN' { 'Yellow' } default { 'Gray' } }
        $msg = ('{0}  {1,-20}  {2}' -f $tag, $row.Step, $row.Detail)
        Write-Host $msg -ForegroundColor $col
        if ($script:LogWriter) { $script:LogWriter.WriteLine("[SUMMARY] $msg") }
    }
    $fails = @($script:Summary | Where-Object { $_.Status -eq 'FAIL' }).Count
    $script:ExitCode = $fails
    Write-SetupLog STEP '============================================'

    # ----- NEXT STEPS (per assignment) -----
    $ser = @(Get-SupportedSerial | Where-Object { $_.Com })
    $ports = if ($ser.Count) { ($ser | ForEach-Object { $_.Com }) -join ', ' } else { '(none detected - plug a board in)' }
    Write-Host ''
    Write-Host '================= NEXT STEPS =================' -ForegroundColor Cyan
    Write-Host ("Detected ESP32 COM port(s): {0}" -f $ports) -ForegroundColor White
    Write-Host ''
    $com1 = if ($ser.Count -ge 1) { $ser[0].Com } else { 'COMx' }
    Write-Host 'Tip: activate the venv in CMD, not PowerShell (PowerShell blocks venv activation).' -ForegroundColor DarkGray
    Write-Host '     open a CMD window in a folder = right-click it -> Open in Terminal -> type: cmd' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '[ pi_cake  -  capybara judge ]' -ForegroundColor Cyan
    Write-Host "  1. open a CMD window in:  $JudgeDir" -ForegroundColor Gray
    Write-Host '  2. venv\Scripts\activate.bat' -ForegroundColor Gray
    Write-Host '  3. edit the TODO in implementation\pi1\src\pi1.cpp (and pi2, pi3)' -ForegroundColor Gray
    Write-Host '  4. python capybara_judge.py        (add --show-diff for wrong-answer diffs)' -ForegroundColor Gray
    Write-Host ''
    Write-Host '[ fractal  -  dual-core renderer ]  (needs ONE ESP32 board)' -ForegroundColor Cyan
    Write-Host "  1. open a CMD window in:  $FractalDir" -ForegroundColor Gray
    Write-Host '  2. venv\Scripts\activate.bat' -ForegroundColor Gray
    Write-Host ("  3. pio run -t upload --upload-port {0}        (flash the firmware)" -f $com1) -ForegroundColor Gray
    Write-Host ("  4. python render.py --port {0}                (open the render window)" -f $com1) -ForegroundColor Gray
    Write-Host '  5. experiment: edit the knob block at the top of src\main.cpp (e.g. ASSIGN_MODE), re-flash' -ForegroundColor Gray
    Write-Host '=============================================' -ForegroundColor Cyan

    if ($fails -eq 0) { Write-SetupLog OK 'ALL GOOD.  Now CLOSE and REOPEN your terminal so PATH refreshes everywhere.' }
    else { Write-SetupLog ERROR "$fails step(s) FAILED." }

    Write-Host ''
    Write-Host ">>> FULL LOG: $LogFile" -ForegroundColor Green
    Write-Host '>>> If anything failed, show/screenshot this file to your TA.' -ForegroundColor Green
    if ($script:LogWriter) {
        $script:LogWriter.WriteLine(">>> FULL LOG: $LogFile")
        try { $script:LogWriter.Flush(); $script:LogWriter.Close() } catch {}
        $script:LogWriter = $null
    }
    try { Stop-Transcript | Out-Null } catch {}
}

exit $script:ExitCode
