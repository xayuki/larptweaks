#requires -Version 5.1
# Build larptweaks-setup.exe and uninstall.exe.
# Payload is zipped from the live app tree, then embedded in the setup executable.

$ErrorActionPreference = 'Stop'

$Installer = Split-Path -Parent $MyInvocation.MyCommand.Path
$App       = Split-Path -Parent $Installer
$Build     = Join-Path $App '_build'
$Payload   = Join-Path $Build 'payload'
$Release   = Join-Path $App 'release'
$Zip       = Join-Path $Build 'payload.zip'

if (Test-Path $Payload) { Remove-Item $Payload -Recurse -Force }
New-Item -ItemType Directory -Force -Path $Payload | Out-Null
New-Item -ItemType Directory -Force -Path $Release | Out-Null

# --- payload ----------------------------------------------------------------
$files = @(
    'host\Larptweaks.exe',
    'host\sdk\Microsoft.Web.WebView2.Core.dll',
    'host\sdk\Microsoft.Web.WebView2.WinForms.dll',
    'host\sdk\WebView2Loader.dll',
    'Larptweaks.ps1',
    'Larptweaks.cmd',
    'catalog.json',
    'README.md',
    'ui\index.html',
    'ui\logo.png',
    'ui\logo-sm.png',
    'ui\wallpaper-preview.jpg'
)
foreach ($f in $files) {
    $src = Join-Path $App $f
    if (-not (Test-Path $src)) { throw "payload source missing: $f" }
    $dstRel = if ($f -like 'ui\*') { $f } else { Split-Path $f -Leaf }
    $dst = Join-Path $Payload $dstRel
    $dstDir = Split-Path $dst -Parent
    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Force -Path $dstDir | Out-Null }
    Copy-Item $src $dst
}

New-Item -ItemType Directory -Force -Path (Join-Path $Payload 'data') | Out-Null
Copy-Item (Join-Path $App 'data\wallpapers') (Join-Path $Payload 'data\wallpapers') -Recurse
Copy-Item (Join-Path $App 'data\powerplans') (Join-Path $Payload 'data\powerplans') -Recurse

if (Test-Path $Zip) { Remove-Item $Zip -Force }
Compress-Archive -Path (Join-Path $Payload '*') -DestinationPath $Zip -CompressionLevel Optimal
Write-Host ("payload {0:N1} MB" -f ((Get-Item $Zip).Length / 1MB))

# --- compiler ---------------------------------------------------------------
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { throw "csc.exe not found" }
$fw = Split-Path -Parent $csc
$refs = @(
    'System.dll', 'System.Core.dll', 'System.Drawing.dll', 'System.Windows.Forms.dll',
    'System.Management.dll', 'System.IO.Compression.dll', 'System.IO.Compression.FileSystem.dll'
) | ForEach-Object { "/reference:$(Join-Path $fw $_)" }

$source   = Join-Path $Installer 'Installer.cs'
$manifest = Join-Path $Installer 'app.manifest'
$icon     = Join-Path $App 'host\larptweaks-white.ico'
$logo     = Join-Path $App 'ui\logo-sm.png'
$common   = @('/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', '/codepage:65001')

$uninstall = Join-Path $Build 'uninstall.exe'
& $csc @common "/out:$uninstall" "/win32manifest:$manifest" "/define:UNINSTALLER_ONLY" `
    "/win32icon:$icon" "/resource:$logo,logo.png" @refs $source
if ($LASTEXITCODE -ne 0) { throw 'uninstaller build failed' }

$setup = Join-Path $Release 'larptweaks-setup.exe'
& $csc @common "/out:$setup" "/win32manifest:$manifest" `
    "/win32icon:$icon" "/resource:$logo,logo.png" `
    "/resource:$Zip,payload.zip" "/resource:$uninstall,uninstall.exe" @refs $source
if ($LASTEXITCODE -ne 0) { throw 'setup build failed' }

Get-ChildItem $Release -Filter '*.exe' | Select-Object Name, @{n='MB';e={[math]::Round($_.Length/1MB,1)}} | Format-Table -AutoSize
