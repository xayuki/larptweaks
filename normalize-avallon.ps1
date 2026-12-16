# Convert the executable subset of the Avallon manifest export into Larptweaks tweaks.
# Entries that only invoke a missing external .ps1 are dropped.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$InFile  = Join-Path $Root '_extract\avallon_tweaks_rejected.json'
$OutFile = Join-Path $Root '_extract\avallon_normalized.json'

$data = Get-Content $InFile -Raw -Encoding UTF8 | ConvertFrom-Json
$list = New-Object System.Collections.ArrayList
$skipped = 0

function ConvertTo-RegAction([string]$Command) {
    # reg add "HKLM\path" /v N /t REG_DWORD /d 0 /f   |   reg delete "HKLM\path" /v N /f
    if ($Command -match '^\s*reg\s+add\s+"(?<key>[^"]+)"(?<rest>.*)$') {
        $key = $Matches.key; $rest = $Matches.rest
        $delete = $false
        $name = '(default)'
        if ($rest -match '/ve') { $name = '(default)' }
        elseif ($rest -match '/v\s+"?([^"\s]+)"?') { $name = $Matches[1] }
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
        if ($kind -eq 'dword' -and $value -match '^\d+$') { $value = [int64]$value }
        if ($key -match '^(HKLM|HKCU|HKCR|HKU)\\(?<p>.+)$') {
            return [ordered]@{ type='reg'; hive=$Matches[1]; path=$Matches.p; name=$name
                               value=$value; kind=$kind; defaultDelete=$true }
        }
    }
    if ($Command -match '^\s*reg\s+delete\s+"(?<key>[^"]+)"\s+/v\s+"?(?<name>[^"\s]+)"?') {
        $key = $Matches.key; $name = $Matches.name
        if ($key -match '^(HKLM|HKCU|HKCR|HKU)\\(?<p>.+)$') {
            return [ordered]@{ type='reg'; hive=$Matches[1]; path=$Matches.p; name=$name; delete=$true }
        }
    }
    return $null
}

$catMap = @{ 'Debloat'='debloat'; 'Post Install'='apps'; 'System Restore'='optimize' }

foreach ($t in $data) {
    $cmds = @($t.apply)
    $bad = $false
    foreach ($c in $cmds) { if ("$c" -match '\.ps1|SCEWIN|sc ewin|SrClient') { $bad = $true } }
    if ($bad -or $cmds.Count -eq 0) { $skipped++; continue }

    $actions = New-Object System.Collections.ArrayList
    $revert  = New-Object System.Collections.ArrayList
    $allReg  = $true
    $isApp   = ($t.category -like 'Post Install*')

    foreach ($c in $cmds) {
        $cmd = [string]$c
        if ($isApp -and $cmd -match '^winget\s+install\s+--id\s+(?<id>\S+)') {
            $null = $actions.Add([ordered]@{ type='cmd'; command=$cmd })
            continue
        }
        $reg = ConvertTo-RegAction $cmd
        if ($reg) { $null = $actions.Add($reg) }
        else {
            $allReg = $false
            $null = $actions.Add([ordered]@{ type='cmd'; command=$cmd })
        }
    }

    foreach ($r in @($t.revert)) {
        if (-not $r) { continue }
        $rc = [string]$r
        if ($rc -match '\.ps1|SrClient') { continue }
        $reg = ConvertTo-RegAction $rc
        if ($reg) { $null = $revert.Add($reg) }
        else { $null = $revert.Add([ordered]@{ type='cmd'; command=$rc }) }
    }

    if ($isApp) {
        $revert = New-Object System.Collections.ArrayList
        foreach ($a in $actions) {
            if ($a.command -match '^winget\s+install\s+--id\s+(?<id>\S+)') {
                $null = $revert.Add([ordered]@{ type='cmd'; command="winget uninstall --id $($Matches.id) --silent --accept-source-agreements" })
            }
        }
    }

    if ($actions.Count -eq 0) { $skipped++; continue }

    $cat = 'optimize'
    if ($catMap.ContainsKey([string]$t.category)) { $cat = $catMap[[string]$t.category] }

    $name = [string]$t.name
    $desc = [string]$t.description
    # drop the extraction note the exporter appended
    $desc = [regex]::Replace($desc, '\s*\[[^\]]*license[^\]]*\]', '').Trim()
    if ($desc.Length -gt 400) { $desc = $desc.Substring(0, 400).Trim() + '...' }

    $risk = 'low'
    if ("$($t.risk)" -match 'medium|moderate') { $risk = 'medium' }
    if ("$($t.risk)" -match 'high') { $risk = 'high' }

    $id = "$($t.id)"
    if (-not $id) { $id = ($name -replace '[^\w]+','-').Trim('-').ToLower() }
    if ($id -notlike 'avl-*') { $id = "avl-$id" }

    $null = $list.Add([ordered]@{
        id = $id
        name = $name
        category = $cat
        description = $desc
        risk = $risk
        recommended = $false
        requiresReboot = [bool]("$name $desc" -match 'reboot|restart|sign out')
        requiresExplorer = [bool]("$name $desc" -match 'Explorer|context menu|taskbar|Start menu')
        actions = @($actions)
        revert = @($revert)
        source = 'avallon'
    })
}

$list | ConvertTo-Json -Depth 14 | Set-Content $OutFile -Encoding UTF8
"avallon normalized: $($list.Count)  skipped: $skipped"
$list | Group-Object { $_.category } | Sort-Object Count -Descending | ForEach-Object { '  {0,-10} {1,4}' -f $_.Name, $_.Count }
