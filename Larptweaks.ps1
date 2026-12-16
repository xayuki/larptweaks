#requires -Version 5.1
<#
    Larptweaks - Windows tweaking engine
    ------------------------------------
    A dependency-free tweaking utility: PowerShell engine + local web UI.

    Usage:
        Larptweaks.cmd                 launch UI (elevates automatically)
        .\Larptweaks.ps1 -List         list catalog ids
        .\Larptweaks.ps1 -Apply id,id  apply tweaks by id
        .\Larptweaks.ps1 -Revert id,id revert tweaks by id

    Nothing leaves this machine. No telemetry, no accounts, no network calls.
#>
param(
    [int]$Port = 8787,
    [switch]$NoBrowser,
    [switch]$List,
    [string[]]$Apply,
    [string[]]$Revert,
    [switch]$Server,
    [switch]$NoElevate
)

$ErrorActionPreference = 'Stop'
$script:Root       = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:CatalogPath = Join-Path $script:Root 'catalog.json'
$script:DataDir    = Join-Path $script:Root 'data'
$script:StatePath  = Join-Path $script:DataDir 'state.json'
$script:BackupDir  = Join-Path $script:DataDir 'backups'
$script:LogPath    = Join-Path $script:DataDir 'larptweaks.log'
$script:UiPath     = Join-Path $script:Root 'ui\index.html'
if (-not (Test-Path $script:UiPath)) {
    # installs built before 1.0.1 shipped the UI flat next to the engine
    $flatUi = Join-Path $script:Root 'index.html'
    if (Test-Path $flatUi) { $script:UiPath = $flatUi }
}
$script:StatusCache = $null
$script:StatusAt = [datetime]::MinValue
$script:QuitRequested = $false
$script:ActionTimedOut = $false
$script:StatsCache = $null
$script:StatsAt = [datetime]::MinValue
$script:SysCache = $null
$script:SysAt = [datetime]::MinValue

foreach ($d in @($script:DataDir, $script:BackupDir)) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
}

# ---------------------------------------------------------------- helpers ----

function Write-Log {
    param([string]$Message, [string]$Level = 'info')
    $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level.ToUpper(), $Message
    Add-Content -Path $script:LogPath -Value $line -Encoding UTF8
    Write-Host $line -ForegroundColor $(switch ($Level) {
        'error' { 'Red' } 'warn' { 'Yellow' } 'ok' { 'Green' } default { 'Gray' }
    })
}

function Get-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-AdminOrElevate {
    if (Get-IsAdmin) { return $true }
    if ($NoElevate) {
        Write-Host 'Running without elevation. HKLM and service tweaks will fail.' -ForegroundColor Yellow
        return $true
    }
    Write-Host 'Larptweaks needs administrator rights. Relaunching elevated...' -ForegroundColor Yellow
    $argsList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    if ($Port -ne 8787) { $argsList += @('-Port', $Port) }
    if ($NoBrowser) { $argsList += '-NoBrowser' }
    try {
        Start-Process -FilePath 'powershell.exe' -ArgumentList $argsList -Verb RunAs | Out-Null
    } catch {
        Write-Host ''
        Write-Host 'Elevation was cancelled. Larptweaks cannot run without admin rights.' -ForegroundColor Red
        Write-Host 'Right-click Larptweaks.cmd and pick "Run as administrator", or run: .\Larptweaks.ps1 -NoElevate' -ForegroundColor DarkGray
        if ($Host.Name -eq 'ConsoleHost') { Read-Host 'Press Enter to close' }
        exit 1
    }
    exit
}

function Get-Catalog {
    if (-not (Test-Path $script:CatalogPath)) { throw "catalog.json not found at $script:CatalogPath" }
    $raw = Get-Content -Path $script:CatalogPath -Raw -Encoding UTF8
    return ($raw | ConvertFrom-Json)
}

function Get-State {
    if ($script:StateCache) { return $script:StateCache }
    if (Test-Path $script:StatePath) {
        try {
            $script:StateCache = (Get-Content $script:StatePath -Raw -Encoding UTF8 | ConvertFrom-Json)
            return $script:StateCache
        } catch { }
    }
    $script:StateCache = [pscustomobject]@{ applied = @(); history = @() }
    return $script:StateCache
}

function Save-State {
    param($State)
    $script:StateCache = $State
    $State | ConvertTo-Json -Depth 12 | Set-Content -Path $script:StatePath -Encoding UTF8
}

# ------------------------------------------------------------ reg plumbing ---

function Resolve-RegPath {
    param([string]$Hive, [string]$Path)
    $h = switch ($Hive.ToUpper()) {
        'HKLM' { 'HKLM:' } 'HKEY_LOCAL_MACHINE' { 'HKLM:' }
        'HKCU' { 'HKCU:' } 'HKEY_CURRENT_USER'  { 'HKCU:' }
        'HKCR' { 'HKCR:' } 'HKU' { 'HKU:' }
        default { "$Hive`:" }
    }
    return "$h\$Path"
}

function Get-RegRoot {
    param([string]$Hive)
    switch ($Hive.ToUpper()) {
        'HKLM' { 'LocalMachine' } 'HKEY_LOCAL_MACHINE' { 'LocalMachine' }
        'HKCU' { 'CurrentUser' }  'HKEY_CURRENT_USER'  { 'CurrentUser' }
        'HKCR' { 'ClassesRoot' }  'HKU' { 'Users' }
        default { 'CurrentUser' }
    }
}

function Test-DefaultName {
    param([string]$Name)
    return ($Name -eq '' -or $Name -eq '(default)' -or $Name -eq '@')
}

function Get-RegValue {
    param([string]$Hive, [string]$Path, [string]$Name)
    try {
        $root = [Microsoft.Win32.Registry]::(Get-RegRoot $Hive)
        $key = $root.OpenSubKey($Path)
        if ($null -eq $key) { return $null }
        $valueName = if (Test-DefaultName $Name) { '' } else { $Name }
        $v = $key.GetValue($valueName, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $key.Close()
        return $v
    } catch { return $null }
}

function Set-RegValue {
    param(
        [string]$Hive, [string]$Path, [string]$Name,
        $Value, [string]$Kind = 'dword'
    )
    $full = Resolve-RegPath $Hive $Path
    if (-not (Test-Path $full)) { New-Item -Path $full -Force | Out-Null }

    $enumKind = switch ($Kind.ToLower()) {
        'dword' { 'DWord' } 'qword' { 'QWord' } 'string' { 'String' }
        'expandstring' { 'ExpandString' } 'binary' { 'Binary' } default { 'String' }
    }

    if (Test-DefaultName $Name) {
        $root = [Microsoft.Win32.Registry]::(Get-RegRoot $Hive)
        $key = $root.CreateSubKey($Path)
        $v = $Value
        if ($enumKind -eq 'DWord') {
            if ($null -eq $v -or "$v" -eq '') { $v = 0 }
            $n = [int64]$v; if ($n -gt 2147483647) { $n -= 4294967296 }
            $v = [int]$n
        } elseif ($enumKind -eq 'QWord') { $v = [int64]$v }
        elseif ($enumKind -eq 'Binary') {
            if ($v -isnot [array]) {
                $clean = "$v" -replace '[\s,]', ''
                if ($clean.Length % 2 -ne 0) { $clean = '0' + $clean }
                $v = [byte[]]($clean -split '(.{2})' | Where-Object { $_ } | ForEach-Object { [Convert]::ToByte($_, 16) })
            }
        } else { $v = [string]$v }
        $key.SetValue('', $v, [Microsoft.Win32.RegistryValueKind]::$enumKind)
        $key.Close()
        return
    }

    switch ($Kind.ToLower()) {
        'dword' {
            if ($null -eq $Value -or "$Value" -eq '') { $Value = 0 }
            $n = [int64]$Value
            if ($n -gt 2147483647) { $n -= 4294967296 }
            New-ItemProperty -Path $full -Name $Name -Value ([int]$n) -PropertyType DWord -Force | Out-Null
        }
        'qword' {
            New-ItemProperty -Path $full -Name $Name -Value ([int64]$Value) -PropertyType QWord -Force | Out-Null
        }
        'string' {
            New-ItemProperty -Path $full -Name $Name -Value ([string]$Value) -PropertyType String -Force | Out-Null
        }
        'expandstring' {
            New-ItemProperty -Path $full -Name $Name -Value ([string]$Value) -PropertyType ExpandString -Force | Out-Null
        }
        'binary' {
            $bytes = @()
            if ($Value -is [array]) { $bytes = [byte[]]$Value }
            elseif ($Value -is [string]) {
                $clean = $Value -replace '[\s,]', ''
                if ($clean.Length % 2 -ne 0) { $clean = '0' + $clean }
                $bytes = [byte[]]($clean -split '(.{2})' | Where-Object { $_ } | ForEach-Object { [Convert]::ToByte($_, 16) })
            }
            New-ItemProperty -Path $full -Name $Name -Value $bytes -PropertyType Binary -Force | Out-Null
        }
        default {
            New-ItemProperty -Path $full -Name $Name -Value $Value -Force | Out-Null
        }
    }
}

function Remove-RegValue {
    param([string]$Hive, [string]$Path, [string]$Name)
    if (Test-DefaultName $Name) {
        try {
            $root = [Microsoft.Win32.Registry]::(Get-RegRoot $Hive)
            $key = $root.OpenSubKey($Path, $true)
            if ($key) { $key.DeleteValue('', $false); $key.Close() }
        } catch { }
        return
    }
    $full = Resolve-RegPath $Hive $Path
    if (Test-Path $full) {
        Remove-ItemProperty -Path $full -Name $Name -Force -ErrorAction SilentlyContinue
    }
}

function Backup-RegValue {
    param([string]$TweakId, [string]$Hive, [string]$Path, [string]$Name)
    # never overwrite the first snapshot: a repeated or resumed apply must not
    # capture the already-applied value as the "original"
    if (Get-BackupRecord -TweakId $TweakId -Hive $Hive -Path $Path -Name $Name) {
        Write-Log "snapshot kept for $TweakId :: $Name"
        return
    }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $file  = Join-Path $script:BackupDir ("{0}_{1}.json" -f ($TweakId -replace '[^\w\-]', '_'), $stamp)
    $existing = Get-RegValue -Hive $Hive -Path $Path -Name $Name
    $exists = $null -ne $existing
    $record = [pscustomobject]@{
        tweakId = $TweakId; hive = $Hive; path = $Path; name = $Name
        existed = $exists; value = $existing; capturedAt = (Get-Date).ToString('o')
    }
    $record | ConvertTo-Json -Depth 6 | Set-Content -Path $file -Encoding UTF8
}

function Get-BackupRecord {
    param([string]$TweakId, [string]$Hive, [string]$Path, [string]$Name)
    $safe = $TweakId -replace '[^\w\-]', '_'
    $files = Get-ChildItem -Path $script:BackupDir -Filter "$safe`_*.json" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending
    foreach ($f in $files) {
        try { $rec = Get-Content -Path $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { continue }
        if ($rec.hive -eq $Hive -and $rec.path -eq $Path -and "$($rec.name)" -eq "$Name") { return $rec }
    }
    return $null
}

# ------------------------------------------------------------- action exec ---

# Runs a process with a hard wall-clock limit, so a command that waits on
# input, a locked service or a stuck installer can never hold a batch forever.
# Output is captured; the whole tree is killed on timeout.
function Invoke-Native {
    param(
        [string]$File,
        [string[]]$Arguments = @(),
        [int]$TimeoutSec = 60,
        [string]$Label = 'command',
        [hashtable]$Env = @{}
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $File
    $psi.Arguments = ($Arguments | ForEach-Object {
        $a = [string]$_
        if ($a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a }
    }) -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    foreach ($key in $Env.Keys) { $psi.EnvironmentVariables[$key] = [string]$Env[$key] }

    $startedAt = Get-Date
    $proc = [Diagnostics.Process]::Start($psi)
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()
    $exited = $proc.WaitForExit($TimeoutSec * 1000)

    if (-not $exited) {
        try { & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /T /F /PID $proc.Id 2>&1 | Out-Null } catch { }
        try { if (-not $proc.HasExited) { $proc.Kill() } } catch { }
        Write-Log ("$Label timed out after ${TimeoutSec}s - process tree killed") 'warn'
        $script:ActionTimedOut = $true
        return [pscustomobject]@{ timedOut = $true; exit = -1; output = ''; ms = [int]((Get-Date) - $startedAt).TotalMilliseconds }
    }

    # a detached grandchild can keep the inherited stdout pipe open; never block on it
    $drained = $true
    try { $drained = $outTask.Wait(2000) -and $errTask.Wait(2000) } catch { $drained = $false }
    $text = ''
    if ($drained) {
        try { $text = (($outTask.Result + "`n" + $errTask.Result)).Trim() } catch { }
    } else {
        Write-Log ("$Label left a background process holding the output pipe") 'warn'
        try { & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /T /F /PID $proc.Id 2>&1 | Out-Null } catch { }
    }

    [pscustomobject]@{
        timedOut = $false
        exit = $proc.ExitCode
        output = $text
        ms = [int]((Get-Date) - $startedAt).TotalMilliseconds
    }
}

# Runs a fragment in a child PowerShell under Invoke-Native.
function Invoke-Isolated {
    param(
        [string]$Script,
        [int]$TimeoutSec = 180,
        [string]$Label = 'action',
        [hashtable]$Env = @{}
    )
    # capture every stream inside the child as plain text; redirected PowerShell
    # otherwise emits CLIXML error/progress blobs into the log
    $wrapped = '$ProgressPreference = ''SilentlyContinue''' + "`n" +
        '& {' + "`n" + $Script + "`n" + '} *>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { "ERROR: " + $_.Exception.Message } else { "$_" } }'
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($wrapped))
    return Invoke-Native -File (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') `
        -Arguments @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded) `
        -TimeoutSec $TimeoutSec -Label $Label -Env $Env
}

function Invoke-Action {
    param($Action, [string]$Direction = 'apply')

    $type = if ($Action.type) { $Action.type } else { 'reg' }

    switch ($type.ToLower()) {
        'reg' {
            if ($Direction -eq 'apply' -and $Action.backup -ne $false) {
                Backup-RegValue -TweakId $Action._tweak -Hive $Action.hive -Path $Action.path -Name $Action.name
            }
            if ($Action.delete -eq $true) {
                Remove-RegValue -Hive $Action.hive -Path $Action.path -Name $Action.name
                Write-Log "reg del $($Action.hive)\$($Action.path) :: $($Action.name)" 'ok'
            } else {
                Set-RegValue -Hive $Action.hive -Path $Action.path -Name $Action.name -Value $Action.value -Kind $Action.kind
                Write-Log "reg set $($Action.hive)\$($Action.path) :: $($Action.name) = $($Action.value) [$($Action.kind)]" 'ok'
            }
        }
        'cmd' {
            Write-Log "cmd: $($Action.command)"
            $r = Invoke-Isolated -Script 'cmd.exe /d /s /c $env:LARPTWEAKS_CMD' -TimeoutSec 120 `
                -Label "cmd: $($Action.command)" -Env @{ LARPTWEAKS_CMD = [string]$Action.command }
            if ($r.output) { Write-Log $r.output 'cmd' }
        }
        'ps' {
            Write-Log "ps: $($Action.script)"
            $r = Invoke-Isolated -Script ([string]$Action.script) -TimeoutSec 150 -Label "ps: $($Action.script)"
            if ($r.output) { Write-Log $r.output 'ps' }
        }
        'service' {
            $startup = if ($Action.startup) { $Action.startup } else { 'Disabled' }
            $map = @{ 'automatic' = 'auto'; 'automaticdelayedstart' = 'delayed-auto'; 'manual' = 'demand'; 'disabled' = 'disabled' }
            $mode = $map["$startup".ToLower()]
            if (-not $mode) { $mode = 'disabled' }
            $sc = Join-Path $env:SystemRoot 'System32\sc.exe'
            $r = Invoke-Native -File $sc -Arguments @('config', [string]$Action.name, 'start=', $mode) `
                -TimeoutSec 30 -Label "service $($Action.name)"
            if ($r.output) { Write-Log $r.output $(if ($r.exit -eq 0) { 'ok' } else { 'warn' }) }
            if ($r.exit -eq 0 -and $Action.stop -ne $false -and $startup -eq 'Disabled') {
                $s = Invoke-Native -File $sc -Arguments @('stop', [string]$Action.name) `
                    -TimeoutSec 45 -Label "service stop $($Action.name)"
                if ($s.output) { Write-Log $s.output 'ok' }
            }
        }
        'appx' {
            if ($Direction -eq 'apply') {
                $child = @'
$p = $env:LARPTWEAKS_PKG
$pkgs = Get-AppxPackage -AllUsers -Name $p -ErrorAction SilentlyContinue
foreach ($x in $pkgs) {
    Remove-AppxPackage -Package $x.PackageFullName -AllUsers -ErrorAction SilentlyContinue
    Write-Output ('appx removed ' + $x.Name)
}
if ($env:LARPTWEAKS_PROV -ne '0') {
    Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like $p } |
        ForEach-Object {
            Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction SilentlyContinue | Out-Null
            Write-Output ('appx deprovisioned ' + $_.DisplayName)
        }
}
'@
                $r = Invoke-Isolated -Script $child -TimeoutSec 180 -Label "appx $($Action.package)" -Env @{
                    LARPTWEAKS_PKG = [string]$Action.package
                    LARPTWEAKS_PROV = if ($Action.provisioned -ne $false) { '1' } else { '0' }
                }
                if ($r.output) { Write-Log $r.output 'ok' }
            }
        }
        'task' {
            $verb = if ($Direction -eq 'apply') { '/Disable' } else { '/Enable' }
            $line = 'schtasks.exe /Change /TN "' + $Action.name + '" ' + $verb
            $r = Invoke-Isolated -Script 'cmd.exe /d /s /c $env:LARPTWEAKS_CMD' -TimeoutSec 45 `
                -Label "task $($Action.name)" -Env @{ LARPTWEAKS_CMD = $line }
            if ($r.output) { Write-Log $r.output 'task' }
        }
        'delete' {
            $child = @'
foreach ($p in ($env:LARPTWEAKS_PATHS -split "`n")) {
    if ($p -and (Test-Path -LiteralPath $p)) {
        Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue
        Write-Output ('deleted ' + $p)
    }
}
'@
            $r = Invoke-Isolated -Script $child -TimeoutSec 120 -Label 'delete' -Env @{
                LARPTWEAKS_PATHS = (@($Action.paths) -join "`n")
            }
            if ($r.output) { Write-Log $r.output 'ok' }
        }
        'shell' {
            # raw shell line, used for bcdedit / powercfg / netsh style one-liners
            Write-Log "shell: $($Action.command)"
            $r = Invoke-Isolated -Script 'cmd.exe /d /s /c $env:LARPTWEAKS_CMD' -TimeoutSec 90 `
                -Label "shell: $($Action.command)" -Env @{ LARPTWEAKS_CMD = [string]$Action.command }
            if ($r.output) { Write-Log $r.output 'shell' }
        }
        'wallpaper' {
            # copy a larptweaks wallpaper in, snapshot the previous desktop, set fill style
            $wallDir = Join-Path $env:LOCALAPPDATA 'larptweaks\wallpapers'
            if (-not (Test-Path $wallDir)) { New-Item -ItemType Directory -Force -Path $wallDir | Out-Null }
            $recordFile = Join-Path $script:BackupDir ('wallpaper_{0}.json' -f ($Action._tweak -replace '[^\w\-]', '_'))

            if (-not ('Larptweaks.Desk' -as [type])) {
                Add-Type -Namespace Larptweaks -Name Desk -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern int SystemParametersInfo(int uAction, int uParam, string lpvParam, int fuWinIni);
'@
            }

            if ($Direction -eq 'apply') {
                $target = $null
                $sw = 0; $sh = 0
                $dir = Join-Path $script:Root 'data\wallpapers'
                if ($Action.file -and $Action.file -ne 'auto') {
                    $cand = Join-Path $dir $Action.file
                    if (Test-Path $cand) { $target = $cand }
                }
                if (-not $target) {
                    try {
                        foreach ($vc in (Get-CimInstance Win32_VideoController -ErrorAction Stop)) {
                            if (-not $vc.CurrentHorizontalResolution) { continue }
                            $area = [int64]$vc.CurrentHorizontalResolution * [int64]$vc.CurrentVerticalResolution
                            if ($area -gt ([int64]$sw * $sh)) {
                                $sw = [int]$vc.CurrentHorizontalResolution
                                $sh = [int]$vc.CurrentVerticalResolution
                            }
                        }
                    } catch { }
                    if (-not $sw) { $sw = 1920; $sh = 1080 }
                    $screenArea = [int64]$sw * $sh
                    $best = $null; $bestArea = [int64]::MaxValue
                    $fallback = $null; $fallbackScore = [double]::MaxValue
                    foreach ($f in (Get-ChildItem $dir -Filter '*.png' -ErrorAction SilentlyContinue)) {
                        if ($f.BaseName -notmatch '(\d+)x(\d+)$') { continue }
                        $fw = [int]$Matches[1]; $fh = [int]$Matches[2]
                        $area = [int64]$fw * $fh
                        $aspect = [math]::Abs(($fw / $fh) - ($sw / $sh))
                        if ($aspect -le 0.03 -and $area -ge ($screenArea * 0.97) -and $area -lt $bestArea) {
                            $best = $f; $bestArea = $area
                        }
                        $score = $aspect * 10 + ([math]::Abs($area - $screenArea) / ([double]$screenArea * 4))
                        if ($score -lt $fallbackScore) { $fallback = $f; $fallbackScore = $score }
                    }
                    if ($best) { $target = $best.FullName } elseif ($fallback) { $target = $fallback.FullName }
                }
                if (-not $target -or -not (Test-Path $target)) { Write-Log 'wallpaper source missing' 'error'; return }

                $desk = $null
                $saved = ''
                if (-not (Test-Path $recordFile)) {
                    # first apply only: never replace the original snapshot on a repeat
                    $desk = Get-ItemProperty 'HKCU:\Control Panel\Desktop' -ErrorAction SilentlyContinue
                    $transcoded = Join-Path $env:APPDATA 'Microsoft\Windows\Themes\TranscodedWallpaper'
                    if (Test-Path $transcoded) {
                        $saved = Join-Path $script:BackupDir ('wallpaper_prev_{0}.jpg' -f ($Action._tweak -replace '[^\w\-]', '_'))
                        Copy-Item $transcoded $saved -Force
                    }
                }
                $name = [IO.Path]::GetFileName($target)
                $landing = Join-Path $wallDir $name
                Copy-Item $target $landing -Force
                if ($desk) {
                    [pscustomobject]@{
                        previous = "$($desk.Wallpaper)"; style = "$($desk.WallpaperStyle)"; tile = "$($desk.TileWallpaper)"
                        saved = $saved; applied = $landing; screen = "${sw}x${sh}"; at = (Get-Date).ToString('o')
                    } | ConvertTo-Json | Set-Content -Path $recordFile -Encoding UTF8
                }

                Set-ItemProperty 'HKCU:\Control Panel\Desktop' -Name Wallpaper -Value $landing
                Set-ItemProperty 'HKCU:\Control Panel\Desktop' -Name WallpaperStyle -Value '10'
                Set-ItemProperty 'HKCU:\Control Panel\Desktop' -Name TileWallpaper -Value '0'
                [Larptweaks.Desk]::SystemParametersInfo(20, 0, $landing, 3) | Out-Null
                Write-Log "wallpaper applied $name for ${sw}x${sh}" 'ok'
            } else {
                if (Test-Path $recordFile) {
                    $rec = Get-Content $recordFile -Raw | ConvertFrom-Json
                    $restore = ''
                    if ($rec.previous -and (Test-Path $rec.previous)) {
                        $restore = $rec.previous
                    } elseif ($rec.saved -and (Test-Path $rec.saved)) {
                        $restore = Join-Path $wallDir 'restored-previous.jpg'
                        Copy-Item $rec.saved $restore -Force
                    }
                    $style = if ($rec.style) { $rec.style } else { '10' }
                    $tile = if ($rec.tile) { $rec.tile } else { '0' }
                    Set-ItemProperty 'HKCU:\Control Panel\Desktop' -Name WallpaperStyle -Value $style
                    Set-ItemProperty 'HKCU:\Control Panel\Desktop' -Name TileWallpaper -Value $tile
                    Set-ItemProperty 'HKCU:\Control Panel\Desktop' -Name Wallpaper -Value $restore
                    [Larptweaks.Desk]::SystemParametersInfo(20, 0, $restore, 3) | Out-Null
                    if ($rec.applied -and (Test-Path $rec.applied)) { Remove-Item $rec.applied -Force -ErrorAction SilentlyContinue }
                    if ($rec.saved -and (Test-Path $rec.saved)) { Remove-Item $rec.saved -Force -ErrorAction SilentlyContinue }
                    Remove-Item $recordFile -Force -ErrorAction SilentlyContinue
                    Write-Log "wallpaper restored $(if ($restore) { $restore } else { 'default' })" 'ok'
                } else {
                    Write-Log 'wallpaper revert: no snapshot recorded' 'warn'
                }
            }
        }
        'powerplan' {
            # import and activate a .pow scheme; revert restores the previous one
            $recordFile = Join-Path $script:BackupDir ('powerplan_{0}.json' -f ($Action._tweak -replace '[^\w\-]', '_'))
            if ($Direction -eq 'apply') {
                if (Test-Path $recordFile) {
                    # repeat apply: keep the original scheme, just make ours active again
                    $rec = Get-Content -Path $recordFile -Raw -Encoding UTF8 | ConvertFrom-Json
                    if ($rec.imported) { powercfg.exe /setactive $rec.imported | Out-Null }
                    Write-Log "powerplan already imported $($rec.imported)" 'ok'
                    return
                }
                $full = Join-Path $script:Root ($Action.file -replace '/', '\')
                if (-not (Test-Path $full)) { Write-Log "powerplan file missing: $full" 'error'; return }
                $active = (powercfg.exe /getactivescheme) -join ' '
                $prev = [regex]::Match($active, '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})').Groups[1].Value
                $out = (powercfg.exe /import $full 2>&1) -join "`n"
                $new = [regex]::Match($out, '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})').Groups[1].Value
                if (-not $new) { Write-Log "powerplan import failed: $out" 'error'; return }
                [pscustomobject]@{ previous = $prev; imported = $new; at = (Get-Date).ToString('o') } |
                    ConvertTo-Json | Set-Content -Path $recordFile -Encoding UTF8
                powercfg.exe /setactive $new | Out-Null
                Write-Log "powerplan imported $new (previous $prev)" 'ok'
            } else {
                if (Test-Path $recordFile) {
                    $rec = Get-Content $recordFile -Raw | ConvertFrom-Json
                    if ($rec.previous) { powercfg.exe /setactive $rec.previous | Out-Null }
                    if ($rec.imported) { powercfg.exe /delete $rec.imported | Out-Null }
                    Remove-Item $recordFile -Force -ErrorAction SilentlyContinue
                    Write-Log "powerplan restored $($rec.previous)" 'ok'
                }
            }
        }
        default {
            Write-Log "unknown action type '$type'" 'warn'
        }
    }
}

function Get-TweakStatus {
    param($Tweak)

    $regActions = @()
    $otherActions = @()
    foreach ($a in $Tweak.actions) {
        if ($a.type -eq 'reg' -and -not $a.delete) { $regActions += $a } else { $otherActions += $a }
    }

    if ($regActions.Count -eq 0) {
        $state = Get-State
        if ($state.applied -contains $Tweak.id) { return 'on' }
        return 'off'
    }

    $match = 0
    foreach ($a in $regActions) {
        $cur = Get-RegValue -Hive $a.hive -Path $a.path -Name $a.name
        if ($null -eq $cur) { continue }
        if ("$($a.kind)" -eq 'binary') {
            $hex = ($cur | ForEach-Object { $_.ToString('X2') }) -join ''
            $want = ("$($a.value)" -replace '[\s,]','')
            if ($hex -ieq $want) { $match++ }
        } elseif ("$cur" -eq "$($a.value)") { $match++ }
    }
    if ($match -eq $regActions.Count) { return 'on' }
    if ($match -gt 0) { return 'partial' }
    return 'off'
}

function Apply-Tweak {
    param($Tweak, [string]$Direction = 'apply')

    Write-Log "=== $Direction :: $($Tweak.id) :: $($Tweak.name)" 'info'

    $list = if ($Direction -eq 'apply') { $Tweak.actions } else { $Tweak.revert }
    if (-not $list -or $list.Count -eq 0) {
        if ($Direction -eq 'revert') {
            # no explicit revert: use the supplied default, else the value snapshotted at apply time
            $list = @()
            foreach ($a in $Tweak.actions) {
                if ($a.type -ne 'reg') { continue }
                if ($a.default -ne $null) {
                    $list += [pscustomobject]@{
                        type = 'reg'; hive = $a.hive; path = $a.path; name = $a.name
                        value = $a.default; kind = $a.kind; backup = $false
                    }
                    continue
                }
                if ($a.defaultDelete -eq $true) {
                    $list += [pscustomobject]@{
                        type = 'reg'; hive = $a.hive; path = $a.path; name = $a.name; delete = $true; backup = $false
                    }
                    continue
                }
                $rec = Get-BackupRecord -TweakId $Tweak.id -Hive $a.hive -Path $a.path -Name $a.name
                if (-not $rec) { continue }
                if ($rec.existed -eq $true) {
                    $v = $rec.value
                    if ($v -is [array]) {
                        $hex = ($v | ForEach-Object { ([int]$_).ToString('X2') }) -join ''
                        $list += [pscustomobject]@{
                            type = 'reg'; hive = $a.hive; path = $a.path; name = $a.name
                            value = $hex; kind = 'binary'; backup = $false
                        }
                    } elseif ($v -is [int] -or $v -is [long] -or $v -is [double]) {
                        $n = [int64]$v
                        $kind = if ($n -gt 2147483647 -or $n -lt -2147483648) { 'qword' } else { 'dword' }
                        $list += [pscustomobject]@{
                            type = 'reg'; hive = $a.hive; path = $a.path; name = $a.name
                            value = $n; kind = $kind; backup = $false
                        }
                    } else {
                        $list += [pscustomobject]@{
                            type = 'reg'; hive = $a.hive; path = $a.path; name = $a.name
                            value = [string]$v; kind = 'string'; backup = $false
                        }
                    }
                } else {
                    $list += [pscustomobject]@{
                        type = 'reg'; hive = $a.hive; path = $a.path; name = $a.name; delete = $true; backup = $false
                    }
                }
            }
            foreach ($a in $Tweak.actions) {
                if ($a.type -eq 'wallpaper') { $list += $a }
            }
        }
    }

    foreach ($a in $list) {
        $a | Add-Member -NotePropertyName _tweak -NotePropertyValue $Tweak.id -Force
        try {
            Invoke-Action -Action $a -Direction $Direction
        } catch {
            Write-Log "action failed on $($Tweak.id): $($_.Exception.Message)" 'error'
        }
    }

    # keep applied state for script-based tweaks
    $state = Get-State
    $applied = @($state.applied)
    if ($Direction -eq 'apply') {
        if ($applied -notcontains $Tweak.id) { $applied += $Tweak.id }
    } else {
        $applied = @($applied | Where-Object { $_ -ne $Tweak.id })
    }
    $history = @($state.history)
    $history = @([pscustomobject]@{
        id = $Tweak.id; name = $Tweak.name; direction = $Direction; at = (Get-Date).ToString('o')
    }) + $history | Select-Object -First 200
    Save-State ([pscustomobject]@{ applied = $applied; history = $history })
}

function New-RestorePoint {
    param([string]$Description = 'Larptweaks')
    try {
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
        Checkpoint-Computer -Description $Description -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
        Write-Log "restore point created: $Description" 'ok'
        return $true
    } catch {
        Write-Log "restore point failed: $($_.Exception.Message)" 'warn'
        return $false
    }
}

# --------------------------------------------------------------- system info -

function Get-HardwareProfile {
    $gpus = @()
    $vendors = @()
    try {
        foreach ($g in (Get-CimInstance Win32_VideoController -ErrorAction Stop)) {
            $name = "$($g.Name)"
            $vendor = 'other'
            if ($name -match 'NVIDIA|GeForce|Quadro|RTX|GTX') { $vendor = 'nvidia' }
            elseif ($name -match 'AMD|Radeon|ATI') { $vendor = 'amd' }
            elseif ($name -match 'Intel') { $vendor = 'intel' }
            $nv = $g.AdapterCompatibility
            if ($vendor -eq 'other' -and $nv) {
                if ($nv -match 'NVIDIA') { $vendor = 'nvidia' }
                elseif ($nv -match 'AMD|Advanced Micro') { $vendor = 'amd' }
                elseif ($nv -match 'Intel') { $vendor = 'intel' }
            }
            $gpus += [pscustomobject]@{
                name   = $name
                vendor = $vendor
                vramGb = if ($g.AdapterRAM -gt 0) { [math]::Round($g.AdapterRAM / 1GB, 1) } else { 0 }
                driver = "$($g.DriverVersion)"
            }
            if ($vendor -ne 'other' -and $vendors -notcontains $vendor) { $vendors += $vendor }
        }
    } catch { }

    $cpuVendor = 'other'
    try {
        $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
        if ("$($cpu.Manufacturer)" -match 'AMD') { $cpuVendor = 'amd' }
        elseif ("$($cpu.Manufacturer)" -match 'Intel') { $cpuVendor = 'intel' }
    } catch { }

    $laptop = $false
    try {
        $enc = Get-CimInstance Win32_SystemEnclosure | Select-Object -First 1
        if ($enc -and ($enc.ChassisTypes | Where-Object { $_ -in 8,9,10,11,14 })) { $laptop = $true }
        if (-not $laptop -and (Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)) { $laptop = $true }
    } catch { }

    $board = ''
    try { $board = (Get-CimInstance Win32_BaseBoard | Select-Object -First 1).Product } catch { }

    # AdapterRAM is a uint32 and caps at 4 GB; the real size lives in the display class key
    try {
        $base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
        $sizes = @{}
        Get-ChildItem $base -ErrorAction SilentlyContinue | ForEach-Object {
            $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
            if ($p.DriverDesc -and $p.'HardwareInformation.qwMemorySize') {
                $sizes["$($p.DriverDesc)"] = [int64]$p.'HardwareInformation.qwMemorySize'
            }
        }
        foreach ($g in $gpus) {
            if ($sizes.ContainsKey($g.name) -and $sizes[$g.name] -gt 0) {
                $g.vramGb = [math]::Round($sizes[$g.name] / 1GB, 1)
            }
        }
    } catch { }

    [pscustomobject]@{
        gpus    = @($gpus)
        vendors = @($vendors)
        cpuVendor = $cpuVendor
        laptop  = $laptop
        board   = $board
    }
}

function Get-SystemInfo {
    $os  = Get-CimInstance Win32_OperatingSystem
    $cs  = Get-CimInstance Win32_ComputerSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $gpu = Get-CimInstance Win32_VideoController | Select-Object -First 1
    $secure = $null
    try { $secure = Confirm-SecureBootUEFI } catch { }
    $tpmPresent = $null
    try { $tpmPresent = (Get-Tpm).TpmPresent } catch { }
    $user = $env:USERNAME
    try {
        $interactive = $cs.UserName
        if ($interactive) { $user = ($interactive -split '\\')[-1] }
    } catch { }
    $hw = Get-HardwareProfile
    [pscustomobject]@{
        computer = $cs.Name
        user     = $user
        gpus     = @($hw.gpus)
        vendors  = @($hw.vendors)
        cpuVendor = $hw.cpuVendor
        laptop   = $hw.laptop
        board    = $hw.board
        os       = ($os.Caption -replace 'Microsoft ', '')
        build    = "$($os.BuildNumber).$((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR)"
        version  = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').DisplayVersion
        cpu      = $cpu.Name.Trim()
        cores    = "$($cpu.NumberOfCores)C / $($cpu.NumberOfLogicalProcessors)T"
        ramGb    = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        gpu      = $gpu.Name
        vramGb   = if ($gpu.AdapterRAM -gt 0) { [math]::Round($gpu.AdapterRAM / 1GB, 1) } else { 0 }
        admin    = (Get-IsAdmin)
        uptime   = ((Get-Date) - $os.LastBootUpTime).ToString('d\d\ h\h\ m\m')
        secureBoot = $secure
        tpm      = $tpmPresent
    }
}

function Get-SystemInfoCached {
    if ($script:SysCache -and ((Get-Date) - $script:SysAt).TotalSeconds -lt 30) { return $script:SysCache }
    $script:SysCache = Get-SystemInfo
    $script:SysAt = Get-Date
    return $script:SysCache
}

function Get-LiveStats {
    if ($script:StatsCache -and ((Get-Date) - $script:StatsAt).TotalMilliseconds -lt 1500) { return $script:StatsCache }

    $cpu = $null
    try {
        $c = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop
        $cpu = [int]$c.PercentProcessorTime
    } catch {
        try { $cpu = [int]((Get-Counter '\Processor(_Total)\% Processor Time' -ErrorAction Stop).CounterSamples[0].CookedValue) } catch { }
    }

    $os = Get-CimInstance Win32_OperatingSystem
    $ramTotal = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
    $ramFree  = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
    $ramUsed  = [math]::Round($ramTotal - $ramFree, 1)

    $gpu = $null
    try {
        $samples = (Get-Counter '\GPU Engine(*)\Utilization Percentage' -ErrorAction Stop).CounterSamples
        if ($samples) {
            $sum = ($samples | Measure-Object -Property CookedValue -Sum).Sum
            if ($sum -gt 100) { $sum = 100 }
            $gpu = [int][math]::Round($sum)
        }
    } catch { }

    $diskFree = $null; $diskTotal = $null
    try {
        $d = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
        if ($d -and $d.Size -gt 0) {
            $diskFree = [math]::Round($d.FreeSpace / 1GB, 1)
            $diskTotal = [math]::Round($d.Size / 1GB, 1)
        }
    } catch { }

    $script:StatsCache = [pscustomobject]@{
        cpu        = $cpu
        gpu        = $gpu
        ramUsedGb  = $ramUsed
        ramTotalGb = $ramTotal
        ramPct     = if ($ramTotal -gt 0) { [int][math]::Round(100 * $ramUsed / $ramTotal) } else { $null }
        uptime     = ((Get-Date) - $os.LastBootUpTime).ToString('d\d\ h\h\ m\m')
        diskFreeGb = $diskFree
        diskTotalGb = $diskTotal
        at         = (Get-Date).ToString('HH:mm:ss')
    }
    $script:StatsAt = Get-Date
    return $script:StatsCache
}

# -------------------------------------------------------------------- http ---

$script:MimeMap = @{
    '.html' = 'text/html; charset=utf-8'
    '.css'  = 'text/css; charset=utf-8'
    '.js'   = 'application/javascript; charset=utf-8'
    '.json' = 'application/json; charset=utf-8'
    '.svg'  = 'image/svg+xml'
    '.png'  = 'image/png'
    '.jpg'  = 'image/jpeg'
    '.jpeg' = 'image/jpeg'
    '.woff2'= 'font/woff2'
    '.ico'  = 'image/x-icon'
}

function Send-Json {
    param($Context, $Data, [int]$Status = 200)
    $json = $Data | ConvertTo-Json -Depth 24 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $Context.Response.StatusCode = $Status
    $Context.Response.ContentType = 'application/json; charset=utf-8'
    $Context.Response.Headers['Cache-Control'] = 'no-store'
    $Context.Response.ContentLength64 = $bytes.Length
    $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Context.Response.OutputStream.Close()
}

function Send-File {
    param($Context, [string]$Path)
    if (-not (Test-Path $Path)) {
        $Context.Response.StatusCode = 404
        $Context.Response.OutputStream.Close()
        return
    }
    $bytes = [IO.File]::ReadAllBytes($Path)
    $ext = [IO.Path]::GetExtension($Path).ToLower()
    $Context.Response.ContentType = if ($script:MimeMap[$ext]) { $script:MimeMap[$ext] } else { 'application/octet-stream' }
    $Context.Response.Headers['Cache-Control'] = 'no-store'
    $Context.Response.ContentLength64 = $bytes.Length
    if ($Context.Request.HttpMethod -ne 'HEAD') {
        $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    }
    $Context.Response.OutputStream.Close()
}

function Start-Stream {
    param($Context)
    $Context.Response.StatusCode = 200
    $Context.Response.ContentType = 'application/x-ndjson'
    $Context.Response.Headers['Cache-Control'] = 'no-store'
    $Context.Response.SendChunked = $true
    return $Context.Response.OutputStream
}

function Send-Chunk {
    param($Stream, $Object)
    $json = ($Object | ConvertTo-Json -Compress -Depth 6) + "`n"
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $Stream.Write($bytes, 0, $bytes.Length)
    $Stream.Flush()
}

function Invoke-Batch {
    param($Context, $Body, [string]$Direction)
    $catalog = Get-Catalog
    $ids = @($Body.ids)
    $wantsStream = "$($Context.Request.Headers['Accept'])" -match 'ndjson'
    $needExplorer = $false
    $okCount = 0
    $failCount = 0
    $index = 0
    $started = Get-Date
    $results = New-Object System.Collections.ArrayList

    $stream = $null
    if ($wantsStream) {
        $stream = Start-Stream $Context
        Send-Chunk $stream ([ordered]@{ type = 'start'; direction = $Direction; total = $ids.Count })
    }

    foreach ($id in $ids) {
        $index++
        $t = $catalog | Where-Object { $_.id -eq $id } | Select-Object -First 1
        $name = if ($t) { $t.name } else { $id }
        $ok = $false
        $tweakStarted = Get-Date
        $script:ActionTimedOut = $false
        if ($t) {
            try {
                Apply-Tweak -Tweak $t -Direction $Direction
                $ok = $true
            } catch {
                $ok = $false
                Write-Log ("batch " + $Direction + " failed: " + $id + " :: " + $_.Exception.Message) 'error'
            }
            if ($t.requiresExplorer -eq $true) { $needExplorer = $true }
        }
        $timedOut = [bool]$script:ActionTimedOut
        if ($timedOut) { $ok = $false }
        $stepMs = [int]((Get-Date) - $tweakStarted).TotalMilliseconds
        if ($ok) { $okCount++ } else { $failCount++ }
        [void]$results.Add([pscustomobject]@{ id = $id; ok = $ok; timedOut = $timedOut })
        if ($stream) {
            Send-Chunk $stream ([ordered]@{
                type = 'step'; index = $index; total = $ids.Count
                id = $id; name = $name; ok = $ok; timedOut = $timedOut; ms = $stepMs
            })
        }
    }

    if ($needExplorer) {
        Write-Log 'restarting Explorer to apply shell changes' 'ok'
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 900
    }

    $script:StatusCache = $null
    $elapsed = [int]((Get-Date) - $started).TotalMilliseconds

    if ($stream) {
        Send-Chunk $stream ([ordered]@{
            type = 'done'; direction = $Direction; total = $ids.Count
            ok = $okCount; failed = $failCount; explorerRestarted = $needExplorer; ms = $elapsed
        })
        $stream.Close()
    } else {
        Send-Json $Context ([pscustomobject]@{ results = $results; explorerRestarted = $needExplorer })
    }
}

function Test-EngineRunning {
    param([int]$P)
    try {
        $r = Invoke-RestMethod -Uri "http://localhost:$P/api/state" -TimeoutSec 2
        if ($null -eq $r -or -not $r.system) { return $null }
        return $r
    } catch { return $null }
}

function Start-Engine {
    Test-AdminOrElevate | Out-Null

    $existing = Test-EngineRunning $Port
    if ($existing -and $existing.system.admin -eq $true) {
        Write-Host "Larptweaks is already running on http://localhost:$Port/" -ForegroundColor Green
        if (-not $NoBrowser) { Start-Process "http://localhost:$Port/" }
        return
    }
    if ($existing) {
        Write-Host "Port $Port is held by an unelevated engine - retiring it for a clean admin instance." -ForegroundColor Yellow
        try { Invoke-RestMethod -Uri "http://localhost:$Port/api/quit" -Method Post -TimeoutSec 3 | Out-Null } catch { }
        for ($w = 0; $w -lt 20; $w++) {
            Start-Sleep -Milliseconds 200
            if (-not (Test-EngineRunning $Port)) { break }
        }
    }

    $listener = $null
    $bound = 0
    for ($p = $Port; $p -lt ($Port + 12); $p++) {
        $candidate = $null
        try {
            $candidate = New-Object System.Net.HttpListener
            $candidate.Prefixes.Add("http://localhost:$p/")
            $candidate.Start()
            $listener = $candidate
            $bound = $p
            break
        } catch {
            if ($candidate) { try { $candidate.Close() } catch { } }
        }
    }

    if (-not $listener) {
        Write-Host "Could not bind a port in the range $Port..$($Port + 11)." -ForegroundColor Red
        if ($Host.Name -eq 'ConsoleHost') { Read-Host 'Press Enter to close' }
        exit 1
    }

    $Port = $bound
    $prefix = "http://localhost:$bound/"
    Write-Log "Larptweaks engine listening on $prefix" 'ok'

    if (-not $NoBrowser) {
        Start-Process $prefix
    }

    while ($listener.IsListening) {
        if ($script:QuitRequested) { break }
        try {
            $ctx = $listener.GetContext()
            $req = $ctx.Request
            $res = $ctx.Response
            $path = $req.Url.AbsolutePath

            switch -Regex ($path) {
                '^/api/catalog$' {
                    Send-Json $ctx (Get-Catalog); continue
                }
                '^/api/system$' {
                    Send-Json $ctx (Get-SystemInfoCached); continue
                }
                '^/api/state$' {
                    $catalog = Get-Catalog
                    $state = Get-State
                    $fresh = $script:StatusCache -and ((Get-Date) - $script:StatusAt).TotalSeconds -lt 15
                    if ($fresh) {
                        $statuses = $script:StatusCache
                    } else {
                        $statuses = [ordered]@{}
                        foreach ($t in $catalog) {
                            try { $statuses[$t.id] = Get-TweakStatus $t } catch { $statuses[$t.id] = 'unknown' }
                        }
                        $script:StatusCache = $statuses
                        $script:StatusAt = Get-Date
                    }
                    Send-Json $ctx ([pscustomobject]@{
                        statuses = $statuses
                        applied  = @($state.applied)
                        history  = @($state.history)
                        system   = (Get-SystemInfoCached)
                    })
                    continue
                }
                '^/api/apply$' {
                    $body = (New-Object IO.StreamReader($req.InputStream, $req.ContentEncoding)).ReadToEnd() | ConvertFrom-Json
                    Invoke-Batch $ctx $body 'apply'
                    continue
                }
                '^/api/revert$' {
                    $body = (New-Object IO.StreamReader($req.InputStream, $req.ContentEncoding)).ReadToEnd() | ConvertFrom-Json
                    Invoke-Batch $ctx $body 'revert'
                    continue
                }
                '^/api/restorepoint$' {
                    $ok = New-RestorePoint
                    Send-Json $ctx ([pscustomobject]@{ ok = $ok }); continue
                }
                '^/api/log$' {
                    $tail = if (Test-Path $script:LogPath) { Get-Content $script:LogPath -Tail 300 } else { @() }
                    Send-Json $ctx ([pscustomobject]@{ lines = @($tail) }); continue
                }
                '^/api/stats$' {
                    Send-Json $ctx (Get-LiveStats)
                    continue
                }
                '^/api/quit$' {
                    $script:QuitRequested = $true
                    Send-Json $ctx ([pscustomobject]@{ ok = $true; port = $bound })
                    continue
                }
                '^/api/reboot$' {
                    Send-Json $ctx ([pscustomobject]@{ ok = $true })
                    Start-Process shutdown.exe -ArgumentList '/r /t 15 /c "Restarting for Larptweaks"' -WindowStyle Hidden
                    continue
                }
                default {
                    if ($path -eq '/') { Send-File $ctx $script:UiPath }
                    else {
                        $rel = [Uri]::UnescapeDataString($path.TrimStart('/')).Replace('/', '\')
                        $full = [IO.Path]::GetFullPath((Join-Path $script:Root $rel))
                        if (-not $full.StartsWith($script:Root, [StringComparison]::OrdinalIgnoreCase)) {
                            $ctx.Response.StatusCode = 403; $ctx.Response.OutputStream.Close(); continue
                        }
                        Send-File $ctx $full
                    }
                    continue
                }
            }
        } catch {
            Write-Log "request error: $($_.Exception.Message)" 'error'
            try { $ctx.Response.StatusCode = 500; $ctx.Response.OutputStream.Close() } catch { }
        }
    }

    try { $listener.Stop(); $listener.Close() } catch { }
    Write-Host 'Larptweaks stopped.' -ForegroundColor DarkGray
}

# --------------------------------------------------------------- cli entry ---

if ($List) {
    $catalog = Get-Catalog
    $catalog | Group-Object category | ForEach-Object {
        Write-Host "`n== $($_.Name) ($($_.Count))" -ForegroundColor Cyan
        $_.Group | ForEach-Object { '  {0,-46} {1}' -f $_.id, $_.name }
    }
    exit
}

if ($Apply -or $Revert) {
    Test-AdminOrElevate | Out-Null
    $catalog = Get-Catalog
    if ($Apply) {
        foreach ($id in $Apply) {
            $t = $catalog | Where-Object { $_.id -eq $id } | Select-Object -First 1
            if ($t) { Apply-Tweak -Tweak $t -Direction 'apply' } else { Write-Host "not found: $id" -ForegroundColor Red }
        }
    }
    if ($Revert) {
        foreach ($id in $Revert) {
            $t = $catalog | Where-Object { $_.id -eq $id } | Select-Object -First 1
            if ($t) { Apply-Tweak -Tweak $t -Direction 'revert' } else { Write-Host "not found: $id" -ForegroundColor Red }
        }
    }
    exit
}

try { Write-Log "launch attempt :: admin=$(Get-IsAdmin) :: port=$Port :: pid=$PID" 'info' } catch { }

Start-Engine





