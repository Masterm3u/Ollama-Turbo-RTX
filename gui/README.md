# Ollama-Turbo-RTX — GUI (WPF / .NET 8)

Windows GUI that exposes **every PowerShell menu action** by launching the bundled `Ollama-Turbo-RTX.ps1` (Machine scope + UAC).

## Download

- **MSI installer:** https://github.com/Masterm3u/Ollama-Turbo-RTX/releases/latest/download/OllamaTurboRTX-Setup.msi
- **Portable EXE:** https://github.com/Masterm3u/Ollama-Turbo-RTX/releases/latest/download/OllamaTurboRTX.exe

App icon / branding assets: `OllamaTurboRTX/Assets/app.ico` + `app.png` (racing llama); full lockup: `ollama-turbo-logo.png`.

## Build

```powershell
# .NET 8 SDK required; MSI also needs: dotnet tool install -g wix
.\publish.ps1                 # framework-dependent (~0.2 MB)
.\publish.ps1 -SelfContained  # standalone (~170 MB)
.\build-msi.ps1 -Version 1.0.0
```

Output: `dist\OllamaTurboRTX.exe`, `dist\OllamaTurboRTX-Setup.msi` (+ `.sha256`).

Framework-dependent builds need **[.NET 8+ Desktop Runtime](https://dotnet.microsoft.com/download/dotnet/8.0)** (`Microsoft.WindowsDesktop.App`). `RollForward=LatestMajor` allows running on newer Desktop runtimes (e.g. .NET 10) when present. The **MSI / SelfContained** builds embed the runtime.

## Behavior

1. Defaults to **English** with live **EN / FR / ES / DE** switching in the top-right language bar.
2. Delegates actions to the bundled `Ollama-Turbo-RTX.ps1` so the GUI and PowerShell CLI stay at 100% feature parity (Machine-wide `OLLAMA_FLASH_ATTENTION` / `OLLAMA_KV_CACHE_TYPE`, UAC elevation for system changes, health checks, VRAM presets, workflows, Undo, and Watchdog).
3. Runs single-model (`4,096` / `16,384` ctx) and multi-model (`7B / 14B / 32B`) benchmarks in an elevated interactive console window with live progress and report export.
4. Reads live GPU status (`nvidia-smi`) and active Machine/User Ollama environment flags in the top status card.
