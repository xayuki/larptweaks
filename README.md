# Larptweaks

A local Windows tweaking utility. PowerShell engine, single-file web UI, no accounts, no telemetry — portable or installed.

- Site — https://larptweaks.github.io
- Download — [larptweaks 1.0.0](https://github.com/xayuki/larptweaks/releases/latest)

```
Larptweaks.cmd            launch the UI (auto-elevates)
Larptweaks.cmd -List      list every tweak id by category
```

CLI:

```powershell
.\Larptweaks.ps1 -List
.\Larptweaks.ps1 -Apply privacy-disable-telemetry,gaming-disable-game-dvr
.\Larptweaks.ps1 -Revert gaming-disable-game-dvr
```

Current catalog: **1442 tweaks** across eleven categories: Privacy 222, Debloat 205, Services 175, Optimize 171, Appearance 169, Hardware 164, Gaming 134, Network 78, Security 54, Apps 46, Updates 24.

## How it works

- `catalog.json` is the tweak database: declarative registry writes, services, appx removals, scheduled tasks, and raw commands.
- The engine serves `ui/index.html` on `http://localhost:8787` and exposes `/api/catalog`, `/api/state`, `/api/apply`, `/api/revert`, `/api/restorepoint`, `/api/log`.
- The UI greets the account that is actually logged into Windows, read from `Win32_ComputerSystem.UserName`.
- Every applied change is logged to `data/larptweaks.log` and the previous registry value is snapshotted to `data/backups/`.
- Toggle a tweak off and the engine writes the documented default back (or deletes the value if there was no default).
- **Auto apply** builds a queue from the catalog with four tiers and ten "keep installed" component groups. Defaults: Light 125, Standard 240, Heavy 248, Extreme 251, keeping Store, Xbox, Edge and OneDrive.
- Appearance → **larptweaks wallpaper** installs the bundled obsidian wallpaper in this display's native resolution, snapshots the previous desktop, and restores it on revert. Renders live in `data/wallpapers/` (13 sizes, 1280×720 → 5120×1440).

## Installer

`installer/Installer.cs` is a single-file WinForms setup. It embeds `payload.zip` as a resource, extracts it to Program Files, writes `uninstall.exe`, creates the Start menu shortcut and registers under Settings > Apps.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\installer\build.ps1
# -> release\larptweaks-setup.exe   (27.7 MB)
```

Both the setup and the uninstaller declare `requireAdministrator`. `larptweaks-setup.exe /silent` installs to the default folder without a desktop shortcut or launch. The uninstaller archives `data\backups`, `state.json` and `larptweaks.log` to `%LOCALAPPDATA%\larptweaks\archive-<timestamp>` before deleting the install folder.

## Release package

`release/` holds everything that ships: `larptweaks-setup.exe`, `README.txt`, and `site/` — the landing page (`index.html`), the full documentation (`docs.html`), shared styles, screenshots from the real client, and `site/downloads/larptweaks-setup.exe` so the site folder uploads as-is. `_extract/site-assets.ps1` regenerates the screenshot set from `_extract/shots/`.

## UI

`ui/index.html` is fully self-contained: no fonts, scripts or images from the network. The logo is embedded as a data URI (`ui/logo.png`, `ui/logo.svg` kept as sources). Open the file directly and it runs in demo mode with a 12-tweak sample; start the engine and it switches to the live catalog automatically.

## Adding tweaks

Edit the files in `catalog-src/`, then run `build-catalog.ps1`. The DSL:

```
T|id|category|name|description|risk|recommended|flags
A|reg|HKLM|SOFTWARE\Path|ValueName|0|dword|default|d
A|svc|ServiceName|Disabled|stop
A|appx|Package.Name|noprov
A|cmd|powercfg /hibernate off
V|reg|...        (optional explicit revert)
```

`flags` accepts `R` (reboot) and `E` (restart Explorer). `d` on the end of a reg action means revert by deleting the value.

External crawls land in `_extract/` and are merged by `build-catalog.ps1`:

| File | Source | Entries |
|---|---|---|
| `winhance_normalized.json` | Winhance catalogs | 489 |
| `tox_merged.json` | ToX batch catalog | 750 |
| `avallon_normalized.json` | Avallon manifest | 136 |
| `paragon_merged.json` | Paragon engine strings | 53 |
| `risxn_normalized.json` | Risxn Free V20 + AMD pack | 35 |
| `miz_normalized.json` | MizTweakz free tier | 19 |
| `hone_normalized.json` | Hone client assets | 7 |
| `atom_normalized.json` | Project Atom PostInstall pack | 124 |
| `catalog-src/*.src` | hand-written / reimplemented | 177 |

Entries are collapsed when every registry target they touch is already covered by an earlier source, so the merged counts above are larger than the final catalog.

## Credits

Tweak definitions were compiled from registry behaviour documented by the Windows tweaking community, with additional settings extracted from the local installations of Winhance (GPL-3.0), ToX Free Utility, Paragon Tweaking Utility, Avallon Tweaking Utility, MizTweakz, Hone, the Risxn tweak packs and the Project Atom PostInstall pack. Only factual configuration data (registry paths, values, service names, commands) was taken. No third-party code, assets or branding is included.

Larptweaks itself is original code. UI design and logo by Ash.
