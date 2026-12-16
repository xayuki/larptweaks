# Changelog

## 1.0.1 — 2026-12-15

Packaging fix. The 1.0.0 installer flattened `ui\` into the install root, so the
engine looked for `ui\index.html`, did not find it, and answered `/` with a 404 —
the window showed "This localhost page can't be found" while the engine itself
was running.

- Installer keeps `ui\index.html`, `ui\logo.png`, `ui\logo-sm.png` and
  `ui\wallpaper-preview.jpg` in `ui\`.
- Installer removes the stale flat copies left by a 1.0.0 install.
- Engine falls back to a flat `index.html` when `ui\index.html` is missing, so an
  older install can never dead-end again.
- Static file responses answer `HEAD` without writing a body (was a 500).

## 1.0.0 — 2026-12-15

- First release: 1,442 tweaks, 11 categories, 4,807 operations.
- Auto apply presets: Light 125, Standard 240, Heavy 248, Extreme 251.
- Snapshot-backed revert, hardware filtering, 13 native wallpapers,
  20 power plans, installer with archive-on-uninstall.
