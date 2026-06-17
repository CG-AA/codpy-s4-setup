# codpy-s4-setup — Windows workshop bootstrap

One-double-click setup for the Section 4 ESP32 assignments. It provisions a fresh (often
messy) Windows machine and clones the grand repo
[`CG-AA/codpy-s4-grand`](https://github.com/CG-AA/codpy-s4-grand) (which holds `pi_cake/` +
`fractal/`).

## For attendees
1. Download this folder as a **ZIP** and extract it (keep `run.bat` and `setup.ps1` together).
2. Plug in your ESP32 board.
3. Double-click **`run.bat`**. Click "Run anyway" on SmartScreen and "Yes" on the one UAC prompt.
4. When it finishes, close the terminal and open a new one.

See [`READ-ME-FIRST.txt`](./READ-ME-FIRST.txt) for the full guide and what to do next.

> **"running scripts is disabled on this system"?** Use `run.bat` (not `setup.ps1` directly).
> It launches PowerShell with `-ExecutionPolicy Bypass`, and if Group Policy blocks even that,
> it auto-falls back to piping the script via stdin (which execution policy can't block). No
> admin or policy change needed.

## What it installs (into `C:\dev`)
- uv → **Python 3.12** (esptool 5.3.0 needs ≥3.10), git
- clones the grand repo; a `venv` per assignment with pinned deps
- CH340 / CP210x USB-serial driver (auto-install, guided fallback)
- the ESP32 build toolchain (pre-warmed) + a test compile of both projects

No host C++ compiler — PlatformIO ships its own xtensa cross-compiler.

## Files
| File | Purpose |
|---|---|
| `run.bat` | launcher (ExecutionPolicy bypass + GPO stdin fallback) |
| `setup.ps1` | the bootstrap (probes → Python → git → clone → venvs → driver → build smoke) |
| `READ-ME-FIRST.txt` | attendee guide |
| `requirements-judge.txt` / `requirements-fractal.txt` | pinned-dep mirrors of each subdir's `requirements.txt` |
| `drivers/` | optional: stage CH341SER (CH340) `.inf` here for offline install |

## For the TA
- The grand-repo URL is baked into `setup.ps1` (`-GrandRepoUrl`); override per cohort with
  `run.bat -GrandRepoUrl <url>`.
- Distribute as a single ZIP (Code → Download ZIP, or a release asset).
- Stage the CH340 driver under `drivers/` if your network can't reach WCH (CP210x auto-downloads).
