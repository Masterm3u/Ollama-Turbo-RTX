@echo off
REM Ollama-Turbo-RTX launcher
REM Language: auto from Windows (en/fr/es/de). Override: Ollama-Turbo-RTX.bat -Lang en
cd /d "%~dp0"
REM UTF-8 console so PS 5.1 does not mangle non-ASCII in the script/UI
chcp 65001 >nul
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Ollama-Turbo-RTX.ps1" %*
pause
