# Changelog

## 1.0.2 — 2026-12-16

Live progress and a stuck-tweak fallback for every batch. Applying a preset (or
reverting everything) now streams one event per tweak from the engine to the UI
instead of waiting for a silent request to finish.

- New run panel: preset name, current tweak, `x / total`, moving bar, elapsed
  time when done, and a clear completed state.
- The engine answers `/api/apply` and `/api/revert` with newline-delimited JSON
  when the client asks for it, and keeps the old JSON response otherwise.
- Every command, script, appx removal, service change, task change and delete
  runs in a child process with a hard wall-clock limit. A command that waits on
  input or a stuck installer is killed and the batch moves to the next tweak.
- A tweak that hits its limit is reported as failed in the panel and the rest of
  the batch continues.
- If the stream itself stalls for 210 seconds or drops, the UI resumes from the
  first unfinished tweak instead of losing the batch. Snapshots are
  first-write-wins, so a retried tweak can never overwrite its own backup.
- The panel shows a live second counter when a single tweak takes unusually
  long, and says plainly when it will be timed out.
- Explorer restart is reported in the panel footer.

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
