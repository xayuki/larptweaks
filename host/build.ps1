#requires -Version 5.1
# Build the larptweaks WebView2 shell.
# Larptweaks.exe    — admin manifest, what the installer ships
# Larptweaks.dev.exe — no manifest, for local work on an unelevated desktop

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Csc  = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $Csc)) { throw "csc.exe not found at $Csc" }

$Framework = Split-Path -Parent $Csc
$refs = @(
    (Join-Path $Framework 'System.dll'),
    (Join-Path $Framework 'System.Core.dll'),
    (Join-Path $Framework 'System.Drawing.dll'),
    (Join-Path $Framework 'System.Windows.Forms.dll'),
    (Join-Path $Root 'sdk\Microsoft.Web.WebView2.Core.dll'),
    (Join-Path $Root 'sdk\Microsoft.Web.WebView2.WinForms.dll')
) | ForEach-Object { "/reference:$_" }

$source = Join-Path $Root 'src\ShellWindow.cs'
$icons = @(
    "/win32icon:$(Join-Path $Root 'larptweaks-white.ico')",
    "/resource:$(Join-Path $Root 'larptweaks-white.ico'),larptweaks-white.ico",
    "/resource:$(Join-Path $Root 'larptweaks-black.ico'),larptweaks-black.ico"
)

$common = @('/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', '/codepage:65001')

$adminOut = Join-Path $Root 'Larptweaks.exe'
& $Csc @common "/out:$adminOut" "/win32manifest:$(Join-Path $Root 'src\app.manifest')" @icons @refs $source
if ($LASTEXITCODE -ne 0) { throw 'admin shell build failed' }
Write-Host "built Larptweaks.exe" -ForegroundColor Green

$devOut = Join-Path $Root 'Larptweaks.dev.exe'
& $Csc @common "/out:$devOut" @icons @refs $source
if ($LASTEXITCODE -ne 0) { throw 'dev shell build failed' }
Write-Host "built Larptweaks.dev.exe" -ForegroundColor Green

Get-ChildItem $Root -Filter 'Larptweaks*.exe' | Select-Object Name, Length | Format-Table -AutoSize
