<#
.SYNOPSIS
    Публикует релиз BackupDotNet на GitHub: создаёт релиз и загружает файлы.

.DESCRIPTION
    Зачем скрипт, если релизы делались руками: api.github.com с этой машины
    периодически недоступен (github.com отвечает, api — нет), и публикация
    срывается на середине. Скрипт можно запустить повторно: он проверяет,
    есть ли уже релиз и какие файлы загружены, и догружает только недостающие.

    Токен берётся из git credential (тот же, которым пушится репозиторий),
    либо из переменной окружения GH_TOKEN.

.PARAMETER Version
    Версия без префикса v, например 1.4.0. По умолчанию — из Directory.Build.props.

.PARAMETER Draft
    Создать как черновик (не виден публично до публикации).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\publish-release.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\publish-release.ps1 -Version 1.4.0
#>

param(
    [string]$Version = "",
    [switch]$Draft
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$repo = 'dpteam/BackupDotNet'

if (-not $Version) {
    $props = Get-Content (Join-Path $root 'Directory.Build.props') -Raw
    if ($props -match '<VersionPrefix>([^<]+)</VersionPrefix>') {
        $Version = $Matches[1].Trim()
    } else {
        throw 'не удалось определить версию из Directory.Build.props'
    }
}

Write-Host "Версия: $Version"

# --- токен ------------------------------------------------------------------
$token = $env:GH_TOKEN
if (-not $token) {
    $cred = "protocol=https`nhost=github.com`n`n" | git credential fill 2>$null
    foreach ($line in $cred) {
        if ($line -match '^password=(.+)$') { $token = $Matches[1].Trim() }
    }
}
if (-not $token) {
    throw 'нет токена: задайте GH_TOKEN или авторизуйтесь в git credential'
}

$headers = @{
    Authorization          = "Bearer $token"
    Accept                 = 'application/vnd.github+json'
    'X-GitHub-Api-Version' = '2022-11-28'
    'User-Agent'           = 'BackupDotNet-release'
}

function Invoke-GitHub($url, $method, $bodyBytes, $contentType) {
    $params = @{
        Uri         = $url
        Method      = $method
        Headers     = $headers
        TimeoutSec  = 120
    }
    if ($bodyBytes) {
        $params.Body = $bodyBytes
        $params.ContentType = $contentType
    }
    return Invoke-RestMethod @params
}

# --- доступность API --------------------------------------------------------
try {
    Invoke-GitHub "https://api.github.com/zen" 'GET' | Out-Null
} catch {
    Write-Host "api.github.com недоступен: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Проверьте сеть (VPN, прокси, DPI). github.com при этом может работать —' -ForegroundColor Yellow
    Write-Host 'тогда релиз придётся опубликовать через веб-интерфейс.' -ForegroundColor Yellow
    exit 1
}

# --- файлы релиза -----------------------------------------------------------
$assets = @(
    @{ Path = (Join-Path $root "artifacts\inno\BackupDotNet-Server-$Version.exe"); Name = "BackupDotNet-Server-$Version.exe" },
    @{ Path = (Join-Path $root "artifacts\inno\BackupDotNet-Agent-$Version.exe");  Name = "BackupDotNet-Agent-$Version.exe" },
    @{ Path = (Join-Path $root "artifacts\BackupDotNet-Setup-$Version.zip");      Name = "BackupDotNet-Setup-$Version.zip" },
    @{ Path = (Join-Path $root "artifacts\BackupDotNet-$Version.zip");            Name = "BackupDotNet-$Version.zip" }
)
foreach ($a in $assets) {
    if (-not (Test-Path $a.Path)) {
        throw "нет файла для загрузки: $($a.Path) — сначала соберите (build.cmd, tools\build-inno.ps1, tools\package.ps1)"
    }
}

$notesPath = Join-Path $root ".github\release-notes\v$Version.md"
if (-not (Test-Path $notesPath)) {
    throw "нет заметок к релизу: $notesPath"
}
$notes = Get-Content $notesPath -Raw -Encoding UTF8

# --- релиз: создать или найти существующий ----------------------------------
$tag = "v$Version"
$release = $null
try {
    $release = Invoke-GitHub "https://api.github.com/repos/$repo/releases/tags/$tag" 'GET'
    Write-Host "Релиз $tag уже существует — догружаю недостающие файлы."
} catch {
    Write-Host "Создаю релиз $tag ..."
    $payload = @{
        tag_name   = $tag
        name       = "BackupDotNet $Version"
        body       = $notes
        draft      = [bool]$Draft
        prerelease = $false
    } | ConvertTo-Json -Depth 3
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $release = Invoke-GitHub "https://api.github.com/repos/$repo/releases" 'POST' $bytes 'application/json; charset=utf-8'
}

# --- загрузка файлов --------------------------------------------------------
$existing = @{}
foreach ($asset in $release.assets) {
    $existing[$asset.name] = $true
}

$uploadBase = ($release.upload_url -split '\{')[0]
foreach ($a in $assets) {
    if ($existing.ContainsKey($a.Name)) {
        Write-Host "  $($a.Name) — уже загружен"
        continue
    }
    Write-Host "  загружаю $($a.Name) ..."
    $data = [System.IO.File]::ReadAllBytes($a.Path)
    $encoded = [System.Uri]::EscapeDataString($a.Name)
    $uploaded = Invoke-GitHub ($uploadBase + "?name=$encoded") 'POST' $data 'application/octet-stream'
    Write-Host ("    {0} — {1:N1} МБ" -f $uploaded.name, ($uploaded.size / 1MB))
}

Write-Host ''
Write-Host "Готово: $($release.html_url)" -ForegroundColor Green
if ($Draft) {
    Write-Host 'Релиз создан как черновик — опубликуйте его в интерфейсе GitHub.' -ForegroundColor Yellow
}
