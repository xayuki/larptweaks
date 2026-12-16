# Normalize the Winhance catalog export into the Larptweaks schema.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$InFile  = Join-Path $Root '_extract\winhance_tweaks.json'
$RecFile = Join-Path $Root '_extract\winhance\Winhance_Recommended_Config.winhance'
$OutFile = Join-Path $Root '_extract\winhance_normalized.json'

$data = Get-Content $InFile -Raw -Encoding UTF8 | ConvertFrom-Json

$recommended = @{}
if (Test-Path $RecFile) {
    $r = Get-Content $RecFile -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($sec in @('Customize','Optimize')) {
        $node = $r.$sec
        if (-not $node) { continue }
        foreach ($f in $node.Features.PSObject.Properties) {
            foreach ($it in $f.Value.Items) { if ($it.IsSelected -eq $true) { $recommended[$it.Id] = $true } }
        }
    }
    if ($r.WindowsApps) { foreach ($it in $r.WindowsApps.Items) { if ($it.IsSelected -eq $true) { $recommended[$it.Id] = $true } } }
}

$catMap = @{
    'GamingPerformance'='gaming'; 'Privacy'='privacy'; 'Explorer'='appearance'; 'Power'='hardware'
    'WindowsApps'='debloat'; 'ContextMenu'='appearance'; 'Taskbar'='appearance'
    'Notifications'='privacy'; 'Update'='updates'; 'WindowsTheme'='appearance'
    'StartMenu'='appearance'; 'Sound'='optimize'; 'TimeRegionLanguage'='appearance'
}
$typeMap = @{ 'REG_DWORD'='dword'; 'REG_QWORD'='qword'; 'REG_SZ'='string'; 'REG_EXPAND_SZ'='expandstring'; 'REG_BINARY'='binary' }
$explorerCats = @('Explorer','ContextMenu','Taskbar','StartMenu','WindowsTheme')

$list = New-Object System.Collections.ArrayList
$skipped = 0

foreach ($s in $data) {
    $risk = 'low'
    if (@('WindowsApps','Power','Update') -contains $s.category) { $risk = 'medium' }
    if ("$($s.id)" -match 'defender|firewall|smb|uac|security|bitlocker|tpm') { $risk = 'high' }

    $actions = New-Object System.Collections.ArrayList
    $revert  = New-Object System.Collections.ArrayList

    $regs = @($s.registry | Where-Object { $_ })
    $simple = ($regs.Count -ge 1) -and ($s.inputType -eq 0)

    if ($simple) {
        foreach ($rg in $regs) {
            if ($null -eq $rg.onValue) { continue }
            $kind = 'dword'
            if ($typeMap.ContainsKey([string]$rg.type)) { $kind = $typeMap[[string]$rg.type] }

            $null = $actions.Add([ordered]@{
                type = 'reg'; hive = $rg.hive; path = $rg.path; name = $(if([string]::IsNullOrEmpty([string]$rg.name)){"(default)"}else{$rg.name})
                value = $rg.onValue; kind = $kind
            })

            if ($null -ne $rg.offValue) {
                $null = $revert.Add([ordered]@{
                    type = 'reg'; hive = $rg.hive; path = $rg.path; name = $(if([string]::IsNullOrEmpty([string]$rg.name)){"(default)"}else{$rg.name})
                    value = $rg.offValue; kind = $kind; backup = $false
                })
            } else {
                $null = $revert.Add([ordered]@{
                    type = 'reg'; hive = $rg.hive; path = $rg.path; name = $(if([string]::IsNullOrEmpty([string]$rg.name)){"(default)"}else{$rg.name})
                    delete = $true; backup = $false
                })
            }
        }
    }

    if ($actions.Count -eq 0) {
        foreach ($cmd in @($s.apply)) {
            if ($cmd) { $null = $actions.Add([ordered]@{ type='ps'; script=[string]$cmd }) }
        }
        foreach ($cmd in @($s.revert)) {
            if ($cmd) { $null = $revert.Add([ordered]@{ type='ps'; script=[string]$cmd }) }
        }
    }

    if ($actions.Count -eq 0) { $skipped++; continue }

    $cat = 'optimize'
    if ($catMap.ContainsKey([string]$s.category)) { $cat = $catMap[[string]$s.category] }

    $desc = ''
    if ($s.description) { $desc = [string]$s.description }

    $name = [string]$s.name
    $reboot = [bool]("$($s.id)" -match 'hibernate|fast-startup|smb1|powershell|8dot3|last-access')

    $null = $list.Add([ordered]@{
        id = $(if("$($s.id)" -like "winhance-*"){"$($s.id)"}else{"winhance-$($s.id)"})
        name = $name
        category = $cat
        description = $desc
        risk = $risk
        recommended = [bool]$recommended[$s.id]
        requiresReboot = $reboot
        requiresExplorer = [bool]($explorerCats -contains $s.category)
        actions = @($actions)
        revert = @($revert)
        source = 'winhance'
    })
}

$list | ConvertTo-Json -Depth 20 | Set-Content $OutFile -Encoding UTF8
"normalized: $($list.Count)  skipped: $skipped  recommended: $(($list | Where-Object { $_.recommended }).Count)"
$list | Group-Object { $_.category } | Sort-Object Count -Descending | ForEach-Object { '  {0,-12} {1,4}' -f $_.Name, $_.Count }


