# Import clean tweaks from the ToX string dump.
# Resolves batch variables, strips non-ASCII garbage, dedupes.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Src  = Join-Path $Root '_extract\tox_uni.txt'
$Out  = Join-Path $Root '_extract\tox_normalized.json'

function ConvertTo-HumanLabel([string]$s) {
    if (-not $s) { return '' }
    $t = $s -replace '[_\-\.]+', ' '
    $t = [regex]::Replace($t, '([a-z0-9])([A-Z])', '$1 $2')
    $t = [regex]::Replace($t, '([A-Z]+)([A-Z][a-z])', '$1 $2')
    return (Get-Culture).TextInfo.ToTitleCase($t.ToLower()).Trim()
}

function Get-ToxCategory([string]$path) {
    $p = $path.ToLower()
    if ($p -match 'dwm') { return 'appearance' }
    if ($p -match 'graphicsdrivers|nvlddmkm|amdwddmg|video|display|\\class\\') { return 'hardware' }
    if ($p -match 'systemprofile|mmcss|games') { return 'gaming' }
    if ($p -match 'tcpip|wlan|network|dnsclient|netbt') { return 'network' }
    if ($p -match 'datacollection|telemetry|diagtrack|wmi\\autologger|sqmclient|siuf') { return 'privacy' }
    if ($p -match 'windows defender|security|firewall|lsa') { return 'security' }
    if ($p -match 'windowsupdate|deliveryoptimization') { return 'updates' }
    if ($p -match 'explorer|taskbar|start|search') { return 'appearance' }
    if ($p -match 'audio|sound') { return 'optimize' }
    if ($p -match 'appx|windows store') { return 'debloat' }
    if ($p -match 'services\\') { return 'services' }
    return 'optimize'
}

$setVars = @{}
$regSeen = @{}
$tweaks  = New-Object System.Collections.ArrayList

$lines = [IO.File]::ReadAllLines($Src)
foreach ($raw in $lines) {
    # drop everything from the first non-ASCII character (localized UI noise)
    $line = [regex]::Replace($raw, '[^\x00-\x7F].*$', '').Trim()
    if (-not $line) { continue }

    if ($line -match '^set\s+"?(?<n>[A-Za-z0-9_]+)=(?<v>[^"]+)"?') {
        $n = $Matches.n; $v = $Matches.v.Trim()
        if ($v -match '^[A-Za-z0-9_]+$' -or $v -match '%') { continue }
        $setVars[$n] = $v
        continue
    }
}

foreach ($raw in $lines) {
    $line = [regex]::Replace($raw, '[^\x00-\x7F].*$', '').Trim()
    if (-not $line) { continue }

    # ---- registry writes
    if ($line -match '^reg\s+add\s+') {
        $expanded = $line
        foreach ($k in $setVars.Keys) { $expanded = $expanded.Replace("%$k%", $setVars[$k]) }
        $expanded = $expanded.Replace('%', '')
        if ($expanded -match '%') { continue }

        if ($expanded -notmatch '^reg\s+add\s+(?:"(?<key>[^"]+)"|(?<key2>\S+))\s+(?=/v|/ve)') { continue }
        $key = if ($Matches.key) { $Matches.key } else { $Matches.key2 }
        if (-not $key) { continue }

        $name = $null; $type = ''; $data = ''
        if ($expanded -match '/ve\b') { $name = '(default)' }
        elseif ($expanded -match '/v\s+"([^"]*)"') { $name = $Matches[1] }
        elseif ($expanded -match '/v\s+(\S+)') { $name = $Matches[1] }
        if (-not $name) { continue }

        if ($expanded -match '/t\s+(\S+)') { $type = $Matches[1] }
        if ($expanded -match '/d\s+"([^"]*)"') { $data = $Matches[1] }
        elseif ($expanded -match '/d\s+(\S+)') { $data = $Matches[1] }

        $hive = 'HKLM'
        $path = $key
        if ($key -match '^(?<h>HKLM|HKCU|HKEY_LOCAL_MACHINE|HKEY_CURRENT_USER)\\(?<p>.+)$') {
            $hive = $Matches.h; $path = $Matches.p
        } else { continue }

        $kind = switch -Regex ($type) {
            'dword' { 'dword' } 'qword' { 'qword' }
            'expand' { 'expandstring' } 'binary' { 'binary' } 'multi' { 'binary' }
            default { if ($data -match '^\d+$') { 'dword' } else { 'string' } }
        }
        $value = $data
        if ($kind -eq 'dword' -and $data -match '^\d+$') { $value = [int64]$data }
        if ($kind -eq 'binary') { continue }

        $dedupe = ("{0}\{1}\{2}" -f $hive,$path,$name).ToLower()
        if ($regSeen.ContainsKey($dedupe)) { continue }
        $regSeen[$dedupe] = $true

        $leaf = ($path -split '\\')[-1]
        $disp = ConvertTo-HumanLabel $name
        if ($disp.Length -lt 4 -or $disp -match '^Value$') { $disp = (ConvertTo-HumanLabel $leaf) + ' ' + $disp }
        if ($disp.Length -lt 4) { $disp = ConvertTo-HumanLabel $leaf }

        $risk = 'low'
        if ($path -match 'GraphicsDrivers|nvlddmkm|amdwddmg|\\Class\\') { $risk = 'medium' }
        if ($name -match 'Tdr|Mitigation|Defender|DisableAnti') { $risk = 'high' }
        if ($path -match 'Windows Defender|mitigations') { $risk = 'high' }

        $null = $tweaks.Add([ordered]@{
            id = 'tox-' + (($path + '-' + $name) -replace '[^\w]+','-').Trim('-').ToLower()
            name = $disp
            category = (Get-ToxCategory $path)
            description = "Registry: $hive\$path -> $name = $value"
            risk = $risk
            recommended = $false
            requiresReboot = [bool]($path -match 'GraphicsDrivers|CurrentControlSet\\Services')
            requiresExplorer = [bool]($path -match 'Explorer|Dwm')
            actions = @([ordered]@{ type='reg'; hive=$hive; path=$path; name=$name; value=$value; kind=$kind })
            revert = @([ordered]@{ type='reg'; hive=$hive; path=$path; name=$name; delete=$true; backup=$false })
            source = 'tox'
        })
        continue
    }

    # ---- services
    if ($line -match '^sc(?:\.exe)?\s+config\s+"?(?<svc>[^"\s]+)"?\s+start=\s*(?<mode>disabled|\d+)') {
        if ($Matches.mode -notmatch 'disabled|^4$') { continue }
        $svc = $Matches.svc
        if (-not $svc -or $svc -match '%|%"|""') { continue }
        $id = 'tox-svc-' + ($svc -replace '[^\w]+','-').ToLower()
        if ($regSeen.ContainsKey($id)) { continue }
        $regSeen[$id] = $true
        $null = $tweaks.Add([ordered]@{
            id = $id; name = (ConvertTo-HumanLabel $svc) + ' service'
            category = 'services'
            description = "Stops and disables the $svc service."
            risk = 'medium'; recommended = $false; requiresReboot = $true; requiresExplorer = $false
            actions = @([ordered]@{ type='service'; name=$svc; startup='Disabled'; stop=$true })
            revert = @([ordered]@{ type='service'; name=$svc; startup='Manual'; stop=$false })
            source = 'tox'
        })
        continue
    }

    # ---- scheduled tasks
    if ($line -match '^schtasks(?:\.exe)?\s+/change\s+/tn\s+"?(?<tn>[^"]+?)"?\s+/disable') {
        $tn = $Matches.tn
        if ($tn -match '%') { continue }
        $id = 'tox-task-' + (($tn -replace '[^\w]+','-').Trim('-')).ToLower()
        if ($id.Length -gt 80) { $id = $id.Substring(0,80) }
        if ($regSeen.ContainsKey($id)) { continue }
        $regSeen[$id] = $true
        $null = $tweaks.Add([ordered]@{
            id = $id; name = 'Disable ' + (ConvertTo-HumanLabel (($tn -split '\\')[-1]))
            category = if ($tn -match 'Application Experience|Feedback|Customer Experience|Error Reporting') { 'privacy' } else { 'services' }
            description = "Disables the scheduled task $tn."
            risk = 'low'; recommended = [bool]($tn -match 'Application Experience|Feedback|Customer Experience'); requiresReboot = $false; requiresExplorer = $false
            actions = @([ordered]@{ type='task'; name=$tn })
            revert = @([ordered]@{ type='task'; name=$tn; enable=$true })
            source = 'tox'
        })
        continue
    }

    # ---- bcd
    if ($line -match '^bcdedit\s+(?<rest>/set|/deletevalue)\s+(?<arg>.+)$') {
        $cmd = "bcdedit $($Matches.rest) $($Matches.arg)".Trim()
        $id = 'tox-bcd-' + (($Matches.arg -replace '[^\w]+','-').Trim('-')).ToLower()
        if ($regSeen.ContainsKey($id)) { continue }
        $regSeen[$id] = $true
        $null = $tweaks.Add([ordered]@{
            id = $id; name = 'BCD ' + (ConvertTo-HumanLabel ($Matches.arg -replace '/',' '))
            category = 'hardware'
            description = "Boot configuration: $cmd"
            risk = 'high'; recommended = $false; requiresReboot = $true; requiresExplorer = $false
            actions = @([ordered]@{ type='shell'; command=$cmd })
            revert = @()
            source = 'tox'
        })
    }
}

$tweaks | ConvertTo-Json -Depth 12 | Set-Content $Out -Encoding UTF8
"imported: $($tweaks.Count)"
$tweaks | Group-Object { $_.category } | Sort-Object Count -Descending | ForEach-Object { '  {0,-12} {1,4}' -f $_.Name, $_.Count }

