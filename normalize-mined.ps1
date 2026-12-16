# Convert the final ToX and Paragon exports into Larptweaks actions.
# Handles reg add/delete/query, sc config, schtasks /change, and raw commands.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Extract = Join-Path $Root '_extract'

function Convert-Human([string]$s) {
    if (-not $s) { return '' }
    $t = $s -replace '[_\-\\.]+', ' '
    $t = [regex]::Replace($t, '([a-z0-9])([A-Z])', '$1 $2')
    $t = [regex]::Replace($t, '([A-Z]+)([A-Z][a-z])', '$1 $2')
    return (Get-Culture).TextInfo.ToTitleCase($t.ToLower()).Trim()
}

function Get-Category([string]$raw, [string]$path) {
    $c = "$raw".ToLower()
    if ($c -match 'gpu|nvidia|amd|graphic') { return 'hardware' }
    if ($c -match 'storage|disk') { return 'optimize' }
    if ($c -match 'power') { return 'hardware' }
    if ($c -match 'input|latency|mouse|keyboard') { return 'optimize' }
    if ($c -match 'debloat|appx') { return 'debloat' }
    if ($c -match 'privacy|telemetry') { return 'privacy' }
    if ($c -match 'security|defender|firewall') { return 'security' }
    if ($c -match 'network|tcp|wifi') { return 'network' }
    if ($c -match 'service') { return 'services' }
    if ($c -match 'update') { return 'updates' }
    if ($c -match 'appearance|theme|explorer') { return 'appearance' }
    if ($c -match 'game|gaming') { return 'gaming' }
    if ($c -match 'performance|system') { return 'optimize' }
    $p = "$path".ToLower()
    if ($p -match 'graphicsdrivers|nvlddmkm|amdwddmg|\\class\\|display') { return 'hardware' }
    if ($p -match 'datacollection|telemetry|diagtrack|autologger|sqmclient|siuf|cloudcontent') { return 'privacy' }
    if ($p -match 'windows defender|mitigations|lsa|firewall') { return 'security' }
    if ($p -match 'windowsupdate|deliveryoptimization') { return 'updates' }
    if ($p -match 'tcpip|wlan|dnsclient|netbt|interfaces') { return 'network' }
    if ($p -match 'dwm|explorer|taskbar|control panel') { return 'appearance' }
    if ($p -match 'systemprofile|mmcss|game') { return 'gaming' }
    if ($p -match 'services\\') { return 'services' }
    return 'optimize'
}

function Convert-RegCommand([string]$cmd) {
    if ($cmd -match '^\s*reg\s+add\s+"(?<key>[^"]+)"(?<rest>.*)$') {
        $key = $Matches.key; $rest = $Matches.rest
        if ($key -notmatch '^(HKLM|HKCU|HKCR|HKU|HKEY_[A-Z_]+)\\(?<p>.+)$') { return $null }
        $hive = ($key -split '\\')[0]; $path = $Matches.p
        $hive = switch -Regex ($hive) {
            'HKLM|HKEY_LOCAL_MACHINE' { 'HKLM' } 'HKCU|HKEY_CURRENT_USER' { 'HKCU' }
            'HKCR' { 'HKCR' } default { 'HKU' }
        }
        $name = '(default)'
        if ($rest -match '/ve\b') { $name = '(default)' }
        elseif ($rest -match '/v\s+"([^"]*)"') { $name = $Matches[1] }
        elseif ($rest -match '/v\s+(\S+)') { $name = $Matches[1] }
        else { return $null }
        $kind = 'dword'
        if ($rest -match '/t\s+(\S+)') {
            $kind = switch -Regex ($Matches[1]) {
                'dword' { 'dword' } 'qword' { 'qword' } 'expand' { 'expandstring' }
                'binary' { 'binary' } 'multi' { 'binary' } default { 'string' }
            }
        }
        $value = ''
        if ($rest -match '/d\s+"([^"]*)"') { $value = $Matches[1] }
        elseif ($rest -match '/d\s+(\S+)') { $value = $Matches[1] }
        if ($kind -eq 'dword' -and "$value" -match '^0x[0-9a-fA-F]+$') { $value = [Convert]::ToInt64($value.Substring(2), 16) }
        elseif ($kind -eq 'dword' -and "$value" -match '^\d+$') { $value = [int64]$value }
        if ($kind -in @('string','expandstring') -and "$value" -match '^0x[0-9a-fA-F]+$') { $value = [Convert]::ToInt64($value.Substring(2), 16) }
        return [ordered]@{ type='reg'; hive=$hive; path=$path; name=$name; value=$value; kind=$kind; defaultDelete=$true }
    }
    if ($cmd -match '^\s*reg\s+delete\s+"(?<key>[^"]+)"\s+/v\s+"?(?<name>[^"\s]+)"?') {
        $key = $Matches.key; $name = $Matches.name
        if ($key -notmatch '^(HKLM|HKCU|HKCR|HKU|HKEY_[A-Z_]+)\\(?<p>.+)$') { return $null }
        $hive = ($key -split '\\')[0]
        $hive = switch -Regex ($hive) {
            'HKLM|HKEY_LOCAL_MACHINE' { 'HKLM' } 'HKCU|HKEY_CURRENT_USER' { 'HKCU' }
            'HKCR' { 'HKCR' } default { 'HKU' }
        }
        return [ordered]@{ type='reg'; hive=$hive; path=$Matches.p; name=$name; delete=$true }
    }
    return $null
}

function Convert-ServiceCommand([string]$cmd) {
    if ($cmd -match '^\s*sc(?:\.exe)?\s+config\s+"?(?<svc>[^"\s]+)"?\s+start=\s*(?<mode>\S+)') {
        $svc = $Matches.svc; $mode = $Matches.mode
        if ($svc -match '%|"') { return $null }
        $startup = switch -Regex ($mode) {
            'disabled|^4$' { 'Disabled' } 'auto' { 'Automatic' } 'demand|^3$' { 'Manual' } default { $null }
        }
        if (-not $startup) { return $null }
        return [ordered]@{ type='service'; name=$svc; startup=$startup; stop=($startup -eq 'Disabled') }
    }
    return $null
}

function Convert-TaskCommand([string]$cmd) {
    if ($cmd -match '^schtasks(?:\.exe)?\s+/change\s+/tn\s+"?(?<tn>[^"]+?)"?\s+/disable') {
        $tn = $Matches.tn
        if ($tn -match '%') { return $null }
        return [ordered]@{ type='task'; name=$tn }
    }
    return $null
}

function Convert-Commands($commands, [string]$Source) {
    $actions = New-Object System.Collections.ArrayList
    foreach ($raw in @($commands)) {
        if (-not $raw) { continue }
        $cmd = [string]$raw

        # read-only probes never belong in an apply list
        if ($cmd -match '^\s*reg\s+query') { continue }

        $reg = Convert-RegCommand $cmd
        if ($reg) { $null = $actions.Add($reg); continue }

        $svc = Convert-ServiceCommand $cmd
        if ($svc) { $null = $actions.Add($svc); continue }

        $task = Convert-TaskCommand $cmd
        if ($task) { $null = $actions.Add($task); continue }

        # browser popups and progress noise are not state changes
        if ($cmd -match '^\s*(taskkill|timeout|ping|cls|color)') { continue }

        $null = $actions.Add([ordered]@{ type='cmd'; command=$cmd })
    }
    return $actions
}

$targets = @(
    @{ In='tox_tweaks.json';     Out='tox_merged.json';     Source='tox';     IdPrefix='tox-' },
    @{ In='paragon_tweaks.json'; Out='paragon_merged.json'; Source='paragon'; IdPrefix='par-' }
)

foreach ($t in $targets) {
    $inPath = Join-Path $Extract $t.In
    if (-not (Test-Path $inPath)) { continue }
    $data = Get-Content $inPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $out = New-Object System.Collections.ArrayList
    $seen = @{}
    $skipped = 0

    foreach ($item in $data) {
        $apply = Convert-Commands $item.apply $t.Source
        if ($apply.Count -eq 0) { $skipped++; continue }

        $revert = Convert-Commands $item.revert $t.Source

        $id = "$($item.id)"
        if (-not $id) { $id = ($item.name -replace '[^\w]+','-').Trim('-').ToLower() }
        if (-not $id) { continue }
        if ($id -notlike "$($t.IdPrefix)*") { $id = "$($t.IdPrefix)$id" }
        if ($seen.ContainsKey($id)) { continue }
        $seen[$id] = $true

        $cat = Get-Category $item.category "$($apply[0].path)"

        $desc = "$($item.description)"
        if ($desc.Length -gt 420) { $desc = $desc.Substring(0, 420).Trim() + '...' }
        if (-not $desc) { $desc = "Imported from $($t.Source): $($item.name)." }

        $risk = 'low'
        if ("$($item.risk)" -match 'medium|moderate') { $risk = 'medium' }
        if ("$($item.risk)" -match 'high') { $risk = 'high' }
        $blob = "$($item.name) $desc"
        if ($blob -match 'defender|mitigation|secure boot|BitLocker|hypervisor|DISM|bcdedit|TdrLevel') { $risk = 'high' }
        elseif ($risk -eq 'low' -and $blob -match 'service|scheduled task|power plan|driver') { $risk = 'medium' }
        foreach ($a in $apply) {
            if ($a.type -eq 'cmd' -and "$($a.command)" -match '\bdel\b|\brmdir\b|Remove-Item|takeown|icacls|Remove-Appx') { $risk = 'high' }
        }

        $null = $out.Add([ordered]@{
            id = $id
            name = "$($item.name)"
            category = $cat
            description = $desc
            risk = $risk
            recommended = $false
            requiresReboot = [bool]($blob -match 'reboot|restart|boot|BCD|DISM|driver')
            requiresExplorer = [bool]($blob -match 'Explorer|taskbar|context menu|Start menu|DWM')
            actions = @($apply)
            revert = @($revert)
            source = $t.Source
        })
    }

    $out | ConvertTo-Json -Depth 16 | Set-Content (Join-Path $Extract $t.Out) -Encoding UTF8
    "$($t.Source): $($out.Count) merged (skipped $skipped)"
    $out | Group-Object { $_.category } | Sort-Object Count -Descending | ForEach-Object { '   {0,-12} {1,4}' -f $_.Name, $_.Count }
}
