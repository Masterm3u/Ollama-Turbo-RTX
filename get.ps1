# Ollama-Turbo-RTX - irm | iex compatible bootstrap (no param block)
# Always fetches the latest commit SHA (avoids stale CDN caching on /main/)
$ErrorActionPreference = "Stop"
$repo = "Masterm3u/Ollama-Turbo-RTX"
$dst  = Join-Path $env:TEMP "Ollama-Turbo-RTX.ps1"

Write-Host "[*] Ollama-Turbo-RTX - downloading (latest commit)..." -ForegroundColor Cyan

$sha = $null
try {
    $headers = @{
        "User-Agent"    = "Ollama-Turbo-RTX"
        "Accept"        = "application/vnd.github+json"
        "Cache-Control" = "no-cache"
    }
    $sha = [string](Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/commits/main" -Headers $headers -TimeoutSec 15).sha
} catch {}

if ($sha) {
    $src = "https://raw.githubusercontent.com/$repo/$sha/Ollama-Turbo-RTX.ps1"
    Write-Host ("    commit: {0}" -f $sha.Substring(0, 7)) -ForegroundColor DarkGray
} else {
    $bust = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $src = "https://cdn.jsdelivr.net/gh/$repo@main/Ollama-Turbo-RTX.ps1?t=$bust"
    Write-Host "    mirror: jsDelivr" -ForegroundColor DarkGray
}

Remove-Item $dst -Force -ErrorAction SilentlyContinue
Invoke-WebRequest -Uri $src -OutFile $dst -UseBasicParsing -Headers @{ "Cache-Control" = "no-cache"; "Pragma" = "no-cache" }

function Save-TurboScriptUtf8Bom {
    param([string]$Path)
    # PS 5.1 -File defaults to system ANSI without BOM; UTF-8 punctuation can break string literals
    $raw = [System.IO.File]::ReadAllBytes($Path)
    if ($raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF) { return }
    $text = [System.Text.Encoding]::UTF8.GetString($raw)
    if ($text.Length -gt 0 -and [int][char]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
    $utf8Bom = New-Object System.Text.UTF8Encoding $true
    [System.IO.File]::WriteAllText($Path, $text, $utf8Bom)
}

Save-TurboScriptUtf8Bom -Path $dst

# Reject outdated/incomplete script (must include NVIDIA prompt logic)
$probe = [System.IO.File]::ReadAllText($dst, (New-Object System.Text.UTF8Encoding $false))
if (-not $probe -or $probe -notmatch 'pendingNvidia') {
    Write-Host "[!!] Outdated/incomplete script - retrying via jsDelivr..." -ForegroundColor Yellow
    $bust = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Invoke-WebRequest -Uri "https://cdn.jsdelivr.net/gh/$repo@main/Ollama-Turbo-RTX.ps1?t=$bust" -OutFile $dst -UseBasicParsing
    Save-TurboScriptUtf8Bom -Path $dst
    $probe = [System.IO.File]::ReadAllText($dst, (New-Object System.Text.UTF8Encoding $false))
}
if (-not $probe -or $probe -notmatch 'pendingNvidia') {
    throw "Unable to download an up-to-date version of Ollama-Turbo-RTX.ps1"
}

$ErrorActionPreference = "Continue"

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)

if (-not $admin) {
    Write-Host "[*] Opening Administrator PowerShell window..." -ForegroundColor Yellow
    Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$dst`"" -Verb RunAs | Out-Null
} else {
    Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
    & $dst
}
