# Environment map: workstation

The docs-improve-loop `SKILL.md` (connectomes-docs, `.cursor/skills/docs-improve-loop/`) links this map by role: it
uses the names below for the paths of the docs site, its venv, media and screenshot browser.

Windows host.

| Name | Value |
|------|-------|
| `$SITE` | `D:\src\git\connectomes-docs` (branch `main`) |
| `$LOOP_ROOT` | `D:\src\git\Docs Automatic Improvement Reports` (outside every repo; venv and `STEERING.md`) |
| `$PY` | `$LOOP_ROOT\.venv\Scripts\python.exe` (venv from `$SITE\requirements.txt`) |
| `$MEDIA` | `D:\Docker\Data\connectomes-docs\media\` (working copies; the GitHub Release is authoritative) |
| `$EDGE` | `C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe` (headless screenshots) |
| Build space | `D:\nornir-test-output\<topic>\` (build copies, venvs, caches, frames; deleted when done) |
