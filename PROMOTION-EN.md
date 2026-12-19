# Ollama-Turbo-RTX — International Promotion & Launch Kit (EN)

Ready-to-paste copy for launching **Ollama-Turbo-RTX** to the global AI / developer community.

**Verified Benchmark Reference (RTX 5080 — `benchmarks/RTX5080_qwen-64k_2026-10-26.txt`):**
- **Hardware:** NVIDIA GeForce RTX 5080 (~15.9 GB) · Intel Core Ultra 9 285K · 31 GB RAM · Windows 11 Pro
- **Model / Context:** `qwen-64k:latest` @ `16,384` tokens (1 warm-up + 3 timed passes, unique prompt per pass, `keep_alive=0`)
- **Stock (Windows default):** `107.6 t/s` · `100%` KV VRAM
- **Turbo Pure Speed (FA only):** `107.81 t/s` (`+0.2%`) · `100%` KV VRAM
- **Turbo Context (FA + Q8):** **`139.28 t/s` (`+29.4%`) · `-50%` KV VRAM**

> **Recommended launch order:** Post to **r/LocalLLaMA** first, gather feedback and community benchmark numbers, then post to **r/ollama** and **r/nvidia** 24–48 hours later.

---

## 1. Reddit Launch Posts

### A. r/LocalLLaMA (Primary Technical Launch)

**Suggested Title (Option 1 — recommended):**
```text
I built a 1-click Windows RTX optimizer + live benchmark for Ollama: +29.4% tokens/s and -50% context VRAM on my RTX 5080 (Flash Attention + Q8 KV Cache)
```

**Alternate Title (Option 2):**
```text
Ollama on Windows disables Flash Attention & Q8 KV Cache by default — I made a 1-click GUI + PowerShell toolkit to unlock it (+29.4% t/s, -50% KV VRAM on RTX 5080)
```

**Body (ready to paste):**
```markdown
Hey r/LocalLLaMA,

Out of the box on Windows, Ollama ships in a conservative compatibility mode: **Flash Attention is off** and the **KV cache is locked to FP16**. On modern NVIDIA RTX 30 / 40 / 50 GPUs, that leaves noticeable throughput and VRAM on the table—especially once you push long contexts in coding tools like Cursor, VS Code Continue, or Open WebUI.

I built **Ollama-Turbo-RTX**: an open-source / source-available 1-click toolkit for Windows (both a **WPF Windows GUI installer** and a **readable plain-text PowerShell CLI**) that detects your NVIDIA GPU, configures Machine-wide `OLLAMA_FLASH_ATTENTION=1` and `OLLAMA_KV_CACHE_TYPE=q8_0`, cleanly restarts Ollama with the flags injected (no logout needed), and runs an automated Stock vs. Turbo benchmark so you can verify your own numbers.

### Real Benchmark on My Machine (No Cherry-Picking)

- **GPU:** NVIDIA GeForce RTX 5080 (~15.9 GB)
- **CPU / RAM:** Intel Core Ultra 9 285K · 31 GB RAM · Windows 11 Pro
- **Model / Context:** `qwen-64k:latest` @ **16,384 tokens**

| Mode | Generation | vs. Stock | Context VRAM |
|------|-----------:|----------:|-------------:|
| Stock (Windows default) | 107.6 t/s | — | 100% |
| Turbo Pure Speed (FA only) | 107.81 t/s | +0.2% | 100% |
| **Turbo Context (FA + Q8)** | **139.28 t/s** | **+29.4%** | **−50%** |

**Methodology (built into the tool):** for each mode → clean Ollama restart → 1 discarded warm-up pass → **3 timed passes** (`num_predict=128`) averaged into the final t/s. Each pass uses a fresh unique prompt + `keep_alive=0` to prevent prompt-cache inflation.

Raw report: https://github.com/Masterm3u/Ollama-Turbo-RTX/blob/main/benchmarks/RTX5080_qwen-64k_2026-10-26.txt

### Key Features
- **1-Click Modes:** Turbo Context (`FA + Q8`), Turbo Pure Speed (`FA` only), and instant 1-key **Rollback** + Undo history snapshots
- **Built-in Benchmarks:** Single-model (4k / 16k ctx) + multi-model (7B / 14B / 32B) with TXT, JSON, CSV, and paste-ready Reddit card export
- **Smart VRAM Presets:** Auto-tunes recommendations for 8 / 12 / 16 / 24 GB+ RTX tiers + Coding vs. Fast Chat workflows
- **System Health & Watchdog:** Checks Ollama version / NVIDIA driver / local API, plus an optional logon watchdog so flags survive updates or reboots
- **Multilingual (EN / FR / ES / DE)** and **CI/CLI friendly** (`-Action`, `-Quiet`, `-Out report.json`)

### Try It (2 Options)

**1. Windows GUI Installer (`Setup.exe` / `.msi` / portable `.exe`):**  
https://github.com/Masterm3u/Ollama-Turbo-RTX/releases/latest

**2. 1-Line Admin PowerShell (zero installer, readable source):**
```powershell
irm https://raw.githubusercontent.com/Masterm3u/Ollama-Turbo-RTX/main/get.ps1 | iex
```

### Source, Trust & License
- **GitHub:** https://github.com/Masterm3u/Ollama-Turbo-RTX
- **Zero telemetry, no obfuscation:** The core script (`Ollama-Turbo-RTX.ps1`) is plain-text PowerShell with published SHA-256 checksums and a clean VirusTotal scan (0/61). The WPF/.NET 8 GUI source is under `gui/` if you prefer building it yourself. Security notes: https://github.com/Masterm3u/Ollama-Turbo-RTX/blob/main/SECURITY.md
- **License:** PolyForm Noncommercial 1.0.0 (free for personal, academic, and non-commercial use).

If you run the built-in benchmark (`[4]`), drop your **GPU + model + Stock vs. FA+Q8 table** in the comments—I'd love to see how this scales on RTX 3090, 4080, 4090, and 5090!
```

**Optional Pinned First Comment (FAQ for r/LocalLLaMA):**
```markdown
Quick FAQ before anyone asks:
- **Why does it ask for Admin (UAC)?** It writes Machine-scope environment variables (`OLLAMA_FLASH_ATTENTION`, `OLLAMA_KV_CACHE_TYPE`, `OLLAMA_HOST`) and restarts Ollama with those variables injected so changes take effect immediately without logging out of Windows.
- **SmartScreen warning on the GUI installer:** It's an unsigned community build, so Windows SmartScreen may show *Unknown publisher* (`More info -> Run anyway`). If you prefer not to run unsigned EXEs, you can inspect/run the plain-text `.ps1` directly or build the GUI from source in `gui/`.
- **Supported GPUs:** Optimized for NVIDIA RTX 30 / 40 / 50 series (RTX 20xx Turing minimum for Flash Attention). AMD/Intel GPUs get a clear message with links to Ollama's GPU docs.
- **Want to verify without `irm | iex`?** Download `Ollama-Turbo-RTX.ps1` directly from the repo, verify `checksums.sha256`, inspect it in Notepad, and run it locally.
```

---

### B. r/ollama (Focused on Everyday Ollama Windows Users)

**Suggested Title:**
```text
I made a free 1-click Windows app + PowerShell tool to enable Flash Attention & Q8 KV Cache in Ollama (+29.4% speed, -50% context VRAM on RTX 5080)
```

**Body (ready to paste):**
```markdown
Hi r/ollama,

If you run Ollama on Windows with an NVIDIA RTX GPU (30 / 40 / 50 series), you've probably seen tips about manually setting `OLLAMA_FLASH_ATTENTION=1` and `OLLAMA_KV_CACHE_TYPE=q8_0`, restarting the tray app, and hoping it actually applied.

I built **Ollama-Turbo-RTX** to make that a 1-click experience—with a live before/after benchmark and 1-click rollback to stock defaults.

### Measured Results on My RTX 5080 (`qwen-64k:latest`, 16k context)
- **Stock Ollama (Windows default):** `107.6 t/s` · `100%` context VRAM
- **Turbo Pure Speed (FA only):** `107.81 t/s` (`+0.2%`) · `100%` context VRAM
- **Turbo Context (FA + Q8):** **`139.28 t/s` (`+29.4%`) · `−50%` context VRAM**

Cutting context VRAM in half makes a huge difference when using Ollama with **Cursor**, **VS Code Continue**, **Open WebUI**, or long multi-turn chats—you can keep larger models or longer context windows loaded on the same GPU.

### What's Included
- **Windows GUI (`Setup.exe` / MSI / portable `.exe`)** + **Admin PowerShell 1-liner** with full feature parity
- **Modes:** Turbo Context (`FA + Q8`), Turbo Pure Speed (`FA`), or instant **Stock Rollback**
- **Live Stock vs. Turbo Benchmark** (1 warm-up + 3 timed runs, unique prompt per run, `keep_alive=0`)
- **Extras:** Smart VRAM presets (8 / 12 / 16 / 24 GB+), VRAM context estimator, health check (Ollama + NVIDIA driver + API), Undo history, and optional reboot watchdog
- **Languages:** EN / FR / ES / DE

### Download / Run
- **GitHub & Full Docs:** https://github.com/Masterm3u/Ollama-Turbo-RTX
- **Windows GUI Installer:** https://github.com/Masterm3u/Ollama-Turbo-RTX/releases/latest
- **Admin PowerShell 1-liner:**
  ```powershell
  irm https://raw.githubusercontent.com/Masterm3u/Ollama-Turbo-RTX/main/get.ps1 | iex
  ```

No telemetry, plain-text PowerShell core (0/61 on VirusTotal + SHA-256 checksums), free for personal & non-commercial use (PolyForm Noncommercial 1.0.0).

Let me know what speedups you get on your RTX card!
```

---

### C. r/nvidia (Hardware Performance Unlock Angle)

**Suggested Title:**
```text
Free RTX performance boost for local AI: I built a 1-click Windows tool for Ollama that delivered +29.4% tokens/s and -50% context VRAM on my RTX 5080
```

**Body (ready to paste):**
```markdown
If you run local LLMs with **Ollama** on an **NVIDIA RTX 30, 40, or 50 series** GPU on Windows, Ollama leaves **Flash Attention off** and keeps the **KV cache in uncompressed FP16** by default for compatibility with older cards.

I built **Ollama-Turbo-RTX**—a free, source-available Windows utility (GUI installer or 1-line PowerShell script) that enables Flash Attention + Q8 KV Cache in 1 click, restarts Ollama cleanly, and runs a built-in Stock vs. Turbo benchmark on your card.

### My RTX 5080 Benchmark (`qwen-64k:latest` @ 16,384 context)
- **Stock Windows Default:** `107.6 t/s` · `100%` context VRAM
- **Turbo Context (Flash Attention + Q8 KV):** **`139.28 t/s` (`+29.4%` faster) · `−50%` context VRAM**

*(3 timed passes after 1 warm-up, fresh unique prompt each pass, `keep_alive=0` so prompt caching can't inflate numbers.)*

### Highlights
- **1-click apply & 1-click rollback** to stock Ollama settings
- **Built-in Stock vs. Turbo benchmark** (single model or 7B / 14B / 32B suite)
- **Smart VRAM presets** for 8 / 12 / 16 / 24 GB+ RTX cards + VRAM context estimator
- **Transparent & telemetry-free:** plain-text PowerShell + open WPF/.NET 8 GUI source, SHA-256 checksums, 0/61 VirusTotal

- **Repo:** https://github.com/Masterm3u/Ollama-Turbo-RTX
- **Windows Installer (`Setup.exe` / MSI / portable):** https://github.com/Masterm3u/Ollama-Turbo-RTX/releases/latest
- **PowerShell 1-liner (Admin):** `irm https://raw.githubusercontent.com/Masterm3u/Ollama-Turbo-RTX/main/get.ps1 | iex`

Curious to see what RTX 3080/3090, 4070/4080/4090, and 5070 Ti/5080/5090 owners measure with the built-in bench!
```

---

### D. r/cursor (Local Ollama + Long Codebase Context Angle)

**Suggested Title:**
```text
Using local Ollama models with Cursor on Windows RTX? I built a 1-click tool that cuts context VRAM in half (-50%) and boosted my RTX 5080 by +29.4% t/s
```

**Body (ready to paste):**
```markdown
Hey r/cursor,

If you run local coding models through **Ollama** on a Windows NVIDIA RTX GPU (30 / 40 / 50 series), you may have noticed replies slowing down or hitting VRAM walls as soon as Cursor sends large multi-file contexts (16k+ tokens).

By default on Windows, Ollama keeps **Flash Attention disabled** and stores the **KV cache in uncompressed FP16**. I built **Ollama-Turbo-RTX**—a free, source-available 1-click Windows utility (WPF GUI + PowerShell CLI) with a built-in **Coding / Cursor preset** that enables Flash Attention + `q8_0` KV caching, cleanly restarts Ollama without logging out, and lets you benchmark Stock vs. Turbo right on your GPU.

### Measured Impact on My RTX 5080 (`qwen-64k:latest` @ 16,384 context)
- **Stock Windows Default:** `107.6 t/s` · `100%` context VRAM
- **Turbo Context (Coding / Cursor — FA + Q8):** **`139.28 t/s` (`+29.4%`) · `−50%` context VRAM**

*(3 timed passes after 1 warm-up, unique anti-cache prompt each pass, `keep_alive=0`.)*

### Why It Helps for Coding Workflows
- **Half the KV cache VRAM** so you can hold larger files / longer context windows in VRAM without spilling to system RAM
- **Dedicated `[8] Coding / Cursor` workflow preset** + Smart VRAM presets (8 / 12 / 16 / 24 GB+ RTX tiers)
- **1-click rollback** to stock Ollama defaults + Undo history snapshots
- **Zero telemetry:** plain-text PowerShell core + open WPF/.NET 8 GUI source, SHA-256 checksums, free for personal/non-commercial use (PolyForm Noncommercial 1.0.0)

### Try It
- **GitHub:** https://github.com/Masterm3u/Ollama-Turbo-RTX
- **Windows GUI Installer (`Setup.exe` / MSI / portable):** https://github.com/Masterm3u/Ollama-Turbo-RTX/releases/latest
- **Admin PowerShell 1-liner:** `irm https://raw.githubusercontent.com/Masterm3u/Ollama-Turbo-RTX/main/get.ps1 | iex`

If you test local coding models with Cursor on an RTX card, drop your GPU + model + before/after t/s in the comments!
```

---

## 2. X (Twitter) & LinkedIn Posts

### A. X (Twitter) — Single Punchy Post (under 280 characters)

```text
Ollama on Windows leaves Flash Attention & Q8 KV Cache OFF by default.

I built Ollama-Turbo-RTX: a 1-click Windows GUI + PowerShell optimizer for NVIDIA RTX 30/40/50.

RTX 5080 (16k ctx):
⚡ +29.4% tokens/s (107.6 → 139.28)
🧠 -50% context VRAM
↩️ 1-click rollback

https://github.com/Masterm3u/Ollama-Turbo-RTX

#LocalLLM #Ollama #RTX5080 #NVIDIA #AI
```

### B. X (Twitter) — Optional 3-Tweet Launch Thread

**Tweet 1 (Hook):**
```text
Running Ollama on a Windows NVIDIA RTX GPU? You're probably leaving ~30% speed and half your context VRAM on the table.

I built Ollama-Turbo-RTX — a 1-click Windows GUI + PowerShell toolkit to unlock Flash Attention + Q8 KV Cache with a live Stock vs. Turbo benchmark. 🧵👇

https://github.com/Masterm3u/Ollama-Turbo-RTX
```

**Tweet 2 (Proof):**
```text
Real numbers on my RTX 5080 (qwen-64k @ 16,384 ctx, 3-pass avg, anti-cache unique prompts):

• Stock Ollama: 107.6 t/s | 100% KV VRAM
• Flash Attention only: 107.81 t/s (+0.2%)
• Flash Attention + Q8 KV: 139.28 t/s (+29.4%) | -50% KV VRAM

Huge difference for long chats & Cursor/VS Code coding.
```

**Tweet 3 (CTA):**
```text
Zero telemetry. Plain-text PowerShell + open WPF/.NET 8 GUI + 1-click rollback + smart VRAM presets + reboot watchdog.

Try the Windows installer or 1-liner:
irm https://raw.githubusercontent.com/Masterm3u/Ollama-Turbo-RTX/main/get.ps1 | iex

Repo & releases: https://github.com/Masterm3u/Ollama-Turbo-RTX

#LocalLLM #Ollama #NVIDIA #RTX #OpenSource #AI
```

---

### C. LinkedIn Post (Developer / AI Engineering Audience)

```text
If you run local LLMs with Ollama on a Windows NVIDIA RTX workstation, you might be running in "safe mode" without realizing it.

By default on Windows, Ollama keeps Flash Attention disabled and locks the KV cache to FP16 to maintain compatibility with older GPUs. On RTX 30, 40, and 50 series cards, that conservative default directly hurts throughput and eats twice as much VRAM for long contexts—especially when using local models in Cursor, VS Code Continue, or RAG workflows.

To remove the friction of manual environment variables and service restarts, I built **Ollama-Turbo-RTX**: a free, source-available 1-click Windows optimizer (WPF GUI installer + PowerShell CLI) with a built-in comparative benchmark.

Measured on my RTX 5080 (`qwen-64k:latest`, 16,384-token context, 3-pass average with fresh anti-cache prompts):
• Stock Windows defaults: 107.6 tokens/s (100% context VRAM)
• Turbo Context (Flash Attention + Q8 KV Cache): 139.28 tokens/s (+29.4%) and ~50% less context VRAM

What it includes:
✅ 1-click Turbo Context (FA + Q8), Turbo Pure Speed (FA), and instant Stock Rollback
✅ Live Stock vs. Turbo benchmark (single model & 7B/14B/32B multi-model) with JSON/CSV/TXT exports
✅ Smart VRAM presets (8–24 GB+ RTX tiers), health checks, Undo history, and an optional reboot watchdog
✅ Transparent & telemetry-free: readable PowerShell core (SHA-256 + 0/61 VirusTotal) + open WPF/.NET 8 GUI

Try it via the Windows installer or a 1-line Admin PowerShell command:
`irm https://raw.githubusercontent.com/Masterm3u/Ollama-Turbo-RTX/main/get.ps1 | iex`

GitHub repository: https://github.com/Masterm3u/Ollama-Turbo-RTX

If you test it on your RTX 3090, 4090, or 5090, I'd love to compare your Stock vs. Turbo numbers in the comments!

#LocalLLM #Ollama #NVIDIA #RTX #AI #GenerativeAI #WindowsDev #LLMOptimization #DeveloperTools
```

---

## 3. GitHub "Awesome" Lists — Pull Request Snippets

### A. One-Line Description (for `awesome-ollama` & `awesome-local-llm`)

**Exact Markdown list entry (copy-paste into `README.md`):**
```markdown
- [Ollama-Turbo-RTX](https://github.com/Masterm3u/Ollama-Turbo-RTX) - 1-click Windows GUI & PowerShell optimizer for Ollama on NVIDIA RTX 30/40/50 GPUs that enables Flash Attention + Q8 KV Cache (+29.4% tokens/s, -50% context VRAM on RTX 5080) with live benchmarking and instant rollback.
```

**Ultra-short variant (if the repo enforces strict character limits):**
```markdown
- [Ollama-Turbo-RTX](https://github.com/Masterm3u/Ollama-Turbo-RTX) - 1-click Windows RTX optimizer for Ollama enabling Flash Attention + Q8 KV Cache (-50% context VRAM, live Stock vs. Turbo benchmark, instant rollback).
```

### B. Ready-to-Use Pull Request Title & Description

**PR Title:**
```text
Add Ollama-Turbo-RTX (Windows RTX optimizer & benchmark for Ollama)
```

**PR Body:**
```markdown
Adds **[Ollama-Turbo-RTX](https://github.com/Masterm3u/Ollama-Turbo-RTX)** — a 1-click Windows GUI and PowerShell toolkit that unlocks Flash Attention and Q8 KV caching for Ollama on NVIDIA RTX 30/40/50 GPUs.

- **Measured impact (RTX 5080, 16k context):** +29.4% generation throughput (107.6 → 139.28 t/s) and ~50% context VRAM reduction
- **Includes:** live Stock vs. Turbo benchmark, smart VRAM presets, health check, reboot watchdog, and 1-click rollback
- **Transparency:** plain-text PowerShell + open WPF/.NET 8 GUI source, zero telemetry, SHA-256 checksums, free for personal/non-commercial use (PolyForm Noncommercial 1.0.0)
```

---

## 4. Pre-Launch Checklist (Before Publishing)

- [x] Switch WPF GUI default language from `fr` to `en` (keep `EN / FR / ES / DE` toggle) and translate hardcoded French errors in `gui/OllamaTurboRTX/TurboEngine.cs`
- [x] Translate `get.ps1` from French to English and localize remaining hardcoded French prompts in `Ollama-Turbo-RTX.ps1`
- [x] Replace remaining French SmartScreen labels in `README.md` and `SECURITY.md` with English (*Unknown publisher* → *More info* → *Run anyway*)
- [x] Align `README.md` GUI section and `gui/README.md` so Machine-scope / UAC behavior matches v1.1+ reality, and fix the VirusTotal hash label in `README.md`
- [x] Update `checksums.sha256` for the modified `Ollama-Turbo-RTX.ps1` and `get.ps1`
- [x] Install one-liner now points straight to the raw `get.ps1` in this repo (the separate `masterm3u.github.io` repo was removed)
- [ ] Rebuild and publish the updated GUI release (`Setup.exe` / `.msi` / portable `.exe`) using `.NET 8 SDK + WiX` so downloads default to English
- [ ] Re-scan the updated `Ollama-Turbo-RTX.ps1` (`115eb0ee…`) on VirusTotal and update the VT link in `README.md` / `SECURITY.md`
- [ ] *(Optional)* Record a 20–30s `assets/demo.gif` showing the GUI or 1-liner + live benchmark for maximum Reddit/X click-through
