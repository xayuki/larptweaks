# Larptweaks catalog compiler
# Reads *.src (pipe DSL) + mined JSON from _extract, emits catalog.json

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$SrcDir = Join-Path $Root 'catalog-src'
$Extract = Join-Path $Root '_extract'
$OutPath = Join-Path $Root 'catalog.json'

function New-Tweak {
    param([string]$Id,[string]$Cat,[string]$Name,[string]$Desc,[string]$Risk,[string]$Rec,[string]$Flags)
    [ordered]@{
        id = $Id; name = $Name; category = $Cat; description = $Desc
        risk = $Risk; recommended = ($Rec -eq '1'); requiresReboot = ($Flags -match 'R')
        requiresExplorer = ($Flags -match 'E')
        actions = @(); revert = @(); source = 'larptweaks'
    }
}

function Convert-RegAction {
    param([string[]]$P)
    # A|reg|HKLM|path|name|value|kind[|default|dfltdelete]
    $a = [ordered]@{ type='reg'; hive=$P[0]; path=$P[1]; name=$P[2] }
    if ($P[3] -eq '*DEL*') { $a.delete = $true }
    else {
        $a.value = $P[3]
        $a.kind  = if ($P.Count -gt 4 -and $P[4]) { $P[4] } else { 'dword' }
    }
    if ($P.Count -gt 5 -and $P[5]) { $a.default = $P[5] }
    if ($P.Count -gt 6 -and $P[6] -eq 'd') { $a.defaultDelete = $true }
    return $a
}

function Convert-Action {
    param([string]$Line,[string]$Tag)
    $p = $Line -split '\|'
    switch ($p[0]) {
        'reg'    { return (Convert-RegAction ($p[1..($p.Count-1)])) }
        'cmd'    { return [ordered]@{ type='cmd'; command=($p[1..($p.Count-1)] -join '|') } }
        'ps'     { return [ordered]@{ type='ps'; script=($p[1..($p.Count-1)] -join '|') } }
        'shell'  { return [ordered]@{ type='shell'; command=($p[1..($p.Count-1)] -join '|') } }
        'svc'    { return [ordered]@{ type='service'; name=$p[1]; startup=$p[2]; stop=($p[3] -ne 'keep') } }
        'appx'   { return [ordered]@{ type='appx'; package=$p[1]; provisioned=($p[2] -ne 'noprov') } }
        'task'   { return [ordered]@{ type='task'; name=$p[1] } }
        'del'    { return [ordered]@{ type='delete'; paths=($p[1] -split ';') } }
        'wallpaper' { return [ordered]@{ type='wallpaper'; file=$p[1] } }
        default  { throw "unknown action '$($p[0])' in $Line" }
    }
}

$tweaks = New-Object System.Collections.Generic.List[object]
$seen = @{}

Get-ChildItem -Path $SrcDir -Filter '*.src' | Sort-Object Name | ForEach-Object {
    $cur = $null
    foreach ($raw in Get-Content $_.FullName -Encoding UTF8) {
        $line = $raw.Trim()
        if (-not $line -or $line.StartsWith('#')) { continue }
        if ($line.StartsWith('T|')) {
            $p = $line -split '\|', 8
            if ($p.Count -lt 8) { throw "bad T line: $line" }
            $cur = New-Tweak -Id $p[1] -Cat $p[2] -Name $p[3] -Desc $p[4] -Risk $p[5] -Rec $p[6] -Flags $p[7]
            if ($seen.ContainsKey($cur.id)) { throw "duplicate id: $($cur.id)" }
            $seen[$cur.id] = $true
            $tweaks.Add($cur)
        }
        elseif ($line.StartsWith('A|')) {
            if (-not $cur) { throw "action before tweak: $line" }
            $cur.actions += (Convert-Action $line.Substring(2) 'A')
        }
        elseif ($line.StartsWith('V|')) {
            if (-not $cur) { throw "revert before tweak: $line" }
            $cur.revert += (Convert-Action $line.Substring(2) 'V')
        }
    }
}

# auto-revert for pure-reg tweaks with no explicit revert
foreach ($t in $tweaks) {
    # service-only tweaks belong in the services view
    if ($t.category -eq 'optimize' -and $t.actions.Count -gt 0) {
        $allSvc = $true
        foreach ($a in $t.actions) { if ($a.type -ne 'service') { $allSvc = $false } }
        if ($allSvc) { $t.category = 'services' }
    }
    if ($t.revert.Count -eq 0 -and $t.actions.Count -gt 0) {
        $auto = @()
        foreach ($a in $t.actions) {
            if ($a.type -eq 'reg') {
                if ($a.defaultDelete -eq $true) {
                    $auto += [ordered]@{ type='reg'; hive=$a.hive; path=$a.path; name=$a.name; delete=$true; backup=$false }
                } elseif ($a.default -ne $null) {
                    $auto += [ordered]@{ type='reg'; hive=$a.hive; path=$a.path; name=$a.name
                                        value=$a.default; kind=$a.kind; backup=$false }
                } else {
                    $auto += [ordered]@{ type='reg'; hive=$a.hive; path=$a.path; name=$a.name; delete=$true; backup=$false }
                }
            } elseif ($a.type -eq 'service') {
                $auto += [ordered]@{ type='service'; name=$a.name; startup='Manual'; stop=$false }
            } elseif ($a.type -eq 'task') {
                $auto += [ordered]@{ type='task'; name=$a.name; enable=$true }
            }
        }
        $t.revert = $auto
    }
}

# ---------------------------------------------------------------- merged data
$mergeFiles = @(
    @{ File='winhance_normalized.json'; Source='winhance' },
    @{ File='tox_merged.json';       Source='tox' },
    @{ File='avallon_normalized.json'; Source='avallon' },
    @{ File='paragon_merged.json';   Source='paragon' },
    @{ File='miz_normalized.json';   Source='miz' },
    @{ File='risxn_normalized.json'; Source='risxn' },
    @{ File='hone_normalized.json';  Source='hone' },
    @{ File='atom_normalized.json';  Source='atom' },

    @{ File='fsos_tweaks.json';     Source='fsos' }
)

$regIndex = @{}
foreach ($t in $tweaks) {
    foreach ($a in $t.actions) {
        if ($a.type -eq 'reg') { $regIndex[("{0}\{1}\{2}" -f $a.hive,$a.path,$a.name).ToLower()] = $t.id }
    }
}

$merged = 0
foreach ($m in $mergeFiles) {
    $path = Join-Path $Extract $m.File
    if (-not (Test-Path $path)) { continue }
    try { $data = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { Write-Host "skip $($m.File): $_" -ForegroundColor Yellow; continue }

    foreach ($item in $data) {
        $id = $item.id
        if (-not $id) { $id = ($item.name -replace '[^\w]+','-').Trim('-').ToLower() }
        if (-not $id) { continue }
        if ($id -notlike "$($m.Source)-*") { $id = "$($m.Source)-$id" }
        if ($seen.ContainsKey($id)) { continue }

        # skip only when every registry target this entry touches is already covered
        $regCount = 0
        $regDupes = 0
        foreach ($a in @($item.actions)) {
            if ($a.type -eq 'reg') {
                $regCount++
                $k = ("{0}\{1}\{2}" -f $a.hive,$a.path,$a.name).ToLower()
                if ($regIndex.ContainsKey($k)) { $regDupes++ }
            }
        }
        if ($regCount -gt 0 -and $regDupes -eq $regCount) { continue }

        $cat = "$($item.category)".ToLower()
        if (-not $cat) { $cat = 'optimize' }
        $cat = switch -Regex ($cat) {
            'gpu|nvidia|amd|intel|hardware' { 'hardware' }
            'debloat|appx|bloat' { 'debloat' }
            'service' { 'services' }
            'update' { 'updates' }
            default { $cat }
        }

        $obj = [ordered]@{
            id = $id
            name = if ($item.name) { $item.name } else { $id }
            category = $cat
            description = if ($item.description) { $item.description } else { '' }
            risk = if ($item.risk) { $item.risk } else { 'low' }
            recommended = [bool]$item.recommended
            requiresReboot = [bool]$item.requiresReboot
            requiresExplorer = $false
            actions = @($item.actions)
            revert = @($item.revert)
            source = $m.Source
        }
        $tweaks.Add($obj)
        $seen[$id] = $true
        foreach ($a in @($item.actions)) {
            if ($a.type -eq 'reg') { $regIndex[("{0}\{1}\{2}" -f $a.hive,$a.path,$a.name).ToLower()] = $id }
        }
        $merged++
    }
    Write-Host "merged $($m.File): $($data.Count) candidates" -ForegroundColor DarkGray
}

# ------------------------------------------- hardware applicability pass ----
foreach ($t in $tweaks) {
    $nameHits = @()
    if ($t.name -match 'NVIDIA|GeForce|RTX|GTX') { $nameHits += 'nvidia' }
    if ($t.name -match '\bAMD\b|Radeon') { $nameHits += 'amd' }
    if ($t.name -match '\bIntel\b') { $nameHits += 'intel' }
    if ($nameHits.Count -eq 1) {
        $t['vendor'] = $nameHits[0]
    } else {
        $blob = "$($t.name) $($t.description) " + (($t.actions | ForEach-Object { "$($_.path) $($_.name) $($_.command) $($_.script)" }) -join ' ')
        $hits = @()
        if ($blob -match 'NVIDIA|GeForce|nvlddmkm|NVAPI|NVML|NvContainer|NvCamera') { $hits += 'nvidia' }
        if ($blob -match 'AMD|Radeon|ULPS|atiesrxx|amdxx|amdwddmg') { $hits += 'amd' }
        if ($blob -match '\bIntel\b|igfx') { $hits += 'intel' }
        $t['vendor'] = if ($hits.Count -eq 1) { $hits[0] } else { $null }
    }

    $installOnly = $false
    if ($t.category -eq 'apps') { $installOnly = $true }
    elseif ($t.actions.Count -gt 0) {
        $allWinget = $true
        foreach ($a in $t.actions) {
            if ($a.type -ne 'cmd' -or "$($a.command)" -notmatch '^\s*winget\s+(install|uninstall)') { $allWinget = $false }
        }
        if ($allWinget) { $installOnly = $true }
    }
    $t['installOnly'] = $installOnly
}

# curation: keep inverted or conflicting entries out of the one-click recommended batch
$curationOff = @(
    'winhance-explorer-autoplay',
    'sec-uac-maximum',
    'av-fso-on',
    'winhance-enable-peek',
    'risxn-visual-input-pack',
    'av-tcp-timestamps-off',
    'miz-high-performance-plan',
    'opt-ultimate-performance',
    'av-hibernation-off',
    'miz-sysmain-superfetch-off',
    'opt-disable-sysmain',
    'av-rsc-off',
    'av-dca-on'
)
foreach ($t in $tweaks) {
    if ($curationOff -contains $t.id) { $t['recommended'] = $false }
}

$tweaks | ConvertTo-Json -Depth 20 | Set-Content -Path $OutPath -Encoding UTF8
$byCat = $tweaks | Group-Object { $_.category } | Sort-Object Count -Descending
Write-Host "`nWrote $($tweaks.Count) tweaks to catalog.json ($merged merged from other tools)" -ForegroundColor Green
$byCat | ForEach-Object { '  {0,-14} {1,4}' -f $_.Name, $_.Count }





