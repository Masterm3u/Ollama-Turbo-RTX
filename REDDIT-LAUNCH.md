# Reddit launch kit (English)

Checklist: (1) `LICENSE` live (done), (2) real bench numbers in `README.md` (done), (3) Windows GUI + installer live (`v1.2.5-gui`, done), (4) optional `assets/demo.gif`.

## Target subs

| Sub | Angle |
|-----|-------|
| **r/LocalLLaMA** | #1 — local inference crowd; lead with real numbers + transparency |
| **r/ollama** | Direct users; 1-click PowerShell + optional Windows GUI |
| **r/PowerShell** | Clean Windows automation, self-elevation, CLI/CI flags |
| **r/nvidia** / **r/pcmasterrace** | Free RTX unlock (GUI installer or 1-liner), no hardware buy |

Tip: post **r/LocalLLaMA** first. Wait for traction before cross-posting.

---

## Title (use as-is)

```
I made a 1-click tool (PowerShell + Windows GUI) to fix Ollama's conservative defaults on Windows RTX GPUs (Flash Attention + Q8 KV Cache)
```

Alternate titles:

```
Ollama on Windows leaves Flash Attention + Q8 KV off by default — 1-click fix for RTX 30/40/50 (+29% t/s on my RTX 5080)
```

```
Free VRAM + +29% gen speed for Ollama on Windows RTX (open-source PowerShell 1-liner + optional GUI, real bench included)
```

---

## Body (r/LocalLLaMA / r/ollama) — ready to paste

```
Hey everyone,

Like many of you, I noticed Ollama runs in very conservative mode out-of-the-box on Windows (disabling Flash Attention and locking the KV cache in FP16 to avoid crashing legacy cards). On modern hardware like RTX 30, 40, and 50 series, this leaves performance on the table — especially with long contexts in Cursor/VS Code.

I built **Ollama-Turbo-RTX**: an open-source, multi-language PowerShell toolkit (plus an optional WPF Windows GUI installer) that detects your NVIDIA GPU, applies Flash Attention + optional Q8 KV caching, restarts the daemon cleanly, and includes a live Stock vs Turbo benchmark.

### Real numbers on my box (not a slide deck)

- GPU: NVIDIA GeForce RTX 5080 (~15.9 GB)
- CPU: Intel Core Ultra 9 285K
- RAM: 31 GB
- OS: Windows 11 Pro
- Model: qwen-64k:latest
- Context: 16384 tokens

| Config | t/s | vs Stock | KV VRAM |
|--------|-----:|--------:|--------:|
| Stock (Windows default) | 107.6 | — | 100% |
| Turbo Pure Speed (FA only) | 107.81 | +0.2% | 100% |
| **Turbo Context (FA + Q8)** | **139.28** | **+29.4%** | **-50%** |

On this machine the winner is **FA + Q8**: ~**+29%** generation throughput and **half** the context VRAM.

Methodology (built into the script): for each mode → 1 warm-up (discarded) + **3 timed runs**, reported value = **average t/s**. Fresh unique prompt each pass + `keep_alive=0` so prompt cache can't fake the score.

### What it does
- Turbo Context (FA + Q8) / Turbo Pure Speed (FA) / 1-key Rollback + Undo snapshots
- Live bench + multi-model (7B/14B/32B) + TXT/JSON/CSV/Reddit card export
- Health check (Ollama version + NVIDIA driver links) / smart VRAM presets (8–24GB+) / Coding vs Fast Chat workflows / reboot watchdog
- Quiet/CI mode, clear AMD/Intel "not supported" message + Ollama GPU docs link
- EN/FR/ES/DE (auto-detect) · PowerShell 1-liner **or** optional Windows GUI (`Setup.exe` / MSI / portable `.exe` with full menu parity)

### Install

**Admin PowerShell (one line, readable source):**

    irm https://raw.githubusercontent.com/Masterm3u/Ollama-Turbo-RTX/main/get.ps1 | iex

**Or Windows GUI installer (`v1.2.5-gui`, Setup.exe / MSI / portable EXE):**
https://github.com/Masterm3u/Ollama-Turbo-RTX/releases/latest

### Repo & trust
https://github.com/Masterm3u/Ollama-Turbo-RTX

PolyForm Noncommercial 1.0.0 (free for personal/non-commercial use). No telemetry. Primary script is plain-text PowerShell (`Ollama-Turbo-RTX.ps1`, VirusTotal 0/61 clean: https://www.virustotal.com/gui/file/8319afe8a4ada9c628027e48722fa5f4d7769dc474b811a1d64886e2a07d980d/detection) with SHA-256 checksums; the optional `.NET 8` GUI can also be built from source under `gui/`. Trust & verification notes: https://github.com/Masterm3u/Ollama-Turbo-RTX/blob/main/SECURITY.md

If you try it, please reply with GPU + model + your Stock/Speed/Context table — curious how this scales on 3090/4090/5090 etc.

If it helped: a GitHub star goes a long way, and optional coffee is at https://buymeacoffee.com/masterm3u
```

---

## Short body (r/PowerShell)

```
Built a 1-click PowerShell toolkit that sets Ollama Machine env vars on Windows RTX (Flash Attention + optional Q8 KV), self-elevates, restarts the daemon cleanly without logout, and runs a comparative inference benchmark (with `-Action`, `-Quiet`, `-Out`, and CI exit codes).

On my RTX 5080 / qwen-64k @ 16k ctx: Stock 107.6 t/s → FA+Q8 139.28 t/s (+29.4%) with ~50% less KV VRAM.

Install (Admin PowerShell):

    irm https://raw.githubusercontent.com/Masterm3u/Ollama-Turbo-RTX/main/get.ps1 | iex

(Also includes an optional open-source WPF/.NET 8 GUI + WiX MSI wrapper under `gui/`.)

Repo: https://github.com/Masterm3u/Ollama-Turbo-RTX
```

---

## Short body (r/nvidia / r/pcmasterrace)

```
If you run local LLMs with Ollama on an RTX 30/40/50, Windows defaults often leave Flash Attention off and keep the KV cache in FP16 "safe mode."

I open-sourced a 1-click optimizer + live benchmark (Windows GUI installer or 1-line PowerShell script). On my RTX 5080 (qwen-64k, 16k ctx):

Stock 107.6 t/s → Turbo Context (FA+Q8) 139.28 t/s (+29.4%) and ~50% less context VRAM.

GUI installer (`Setup.exe` / MSI / portable): https://github.com/Masterm3u/Ollama-Turbo-RTX/releases/latest

Or Admin PowerShell 1-liner:

    irm https://raw.githubusercontent.com/Masterm3u/Ollama-Turbo-RTX/main/get.ps1 | iex

Repo: https://github.com/Masterm3u/Ollama-Turbo-RTX
```

---

## Comment to pin under your own post

```
Quick FAQ:
- Needs Admin for Machine env vars (so Ollama picks up flags cleanly without logging out)
- RTX 30/40/50 recommended for Turbo (RTX 20xx Turing min for FA); AMD/Intel get a clear "not supported" message + Ollama GPU docs link
- Optional Windows GUI (`v1.2.5-gui`): `Setup.exe`, `.msi`, or portable `.exe` on Releases (unsigned open-source build, so SmartScreen may prompt — or inspect/build from `gui/`, or use the plain-text `.ps1`)
- Menu: [4] live bench (warns if 8-15+ min on big cards) · [M] multi-model · [6] health · [7] VRAM preset · [8] workflow · [9] undo · [A] VRAM estimate · [W] reboot watchdog · [S] star/coffee
- CLI: `-Action install-context|bench|health|smart -Quiet -Out report.json`
- Full raw report: https://github.com/Masterm3u/Ollama-Turbo-RTX/blob/main/benchmarks/RTX5080_qwen-64k_2026-10-26.txt
- Docs: https://github.com/Masterm3u/Ollama-Turbo-RTX#interactive-menu
- Stars: https://github.com/Masterm3u/Ollama-Turbo-RTX · coffee: https://buymeacoffee.com/masterm3u
```
