<#
.SYNOPSIS
    Публикует релиз BackupDotNet на GitHub: создаёт релиз и загружает файлы.

.DESCRIPTION
    Зачем скрипт, если релизы делались руками: две проблемы, которые ломают
    публикацию именно на этой машине.

    1. api.github.com периодически подменяется в DNS на чужой адрес (заглушка
       провайдера): соединение рвётся на рукопожатии, хотя github.com
       открывается. Поэтому скрипт спрашивает настоящий адрес у публичного
       DNS и, если обычный путь не работает, ходит напрямую по IP
       (curl --resolve).

    2. Публикация может оборваться на середине. Скрипт можно запускать
       повторно: он проверяет, есть ли релиз и какие файлы уже загружены,
       и догружает только недостающие.

    Токен берётся из git credential (тот же, которым пушится репозиторий),
    либо из переменной окружения GH_TOKEN.

.PARAMETER Version
    Версия без префикса v, например 1.4.0. По умолчанию — из Directory.Build.props.

.PARAMETER Draft
    Создать как черновик (не виден публично до публикации).

.PARAMETER ApiIp
    Явно указать адрес api.github.com, если автоопределение не сработало.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\publish-release.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\publish-release.ps1 -Version 1.4.0 -Draft
#>

param(
    [string]$Version = "",
    [switch]$Draft,
    [string]$ApiIp = "",
    # Скачать загруженное обратно и сверить хеши. По умолчанию включено:
    # именно эта проверка поймала файл, оставшийся от прошлой сборки.
    [bool]$Verify = $true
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
$tag = "v$Version"
Write-Host "Версия: $Version (тег $tag)"

# ---------------------------------------------------------------- токен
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

# ---------------------------------------------------------------- адрес API
# Обычный DNS на этой машине отдаёт заглушку провайдера, поэтому настоящий
# адрес спрашиваем у публичных серверов. Если и они молчат — берём известный.
function Resolve-ApiIp {
    # nslookup пишет «Неавторитетный ответ» в stderr, а при
    # ErrorActionPreference=Stop это становится ошибкой. На время разбора
    # адреса глушим ошибки: пустой ответ здесь — нормальная ситуация.
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'SilentlyContinue'
    try {
        foreach ($dns in @('8.8.8.8', '1.1.1.1', '77.88.8.8')) {
            $out = & nslookup api.github.com $dns 2>$null
            foreach ($line in $out) {
                # Берём только строки вида «Address:  140.82.x.x» — имя
                # сервера в выводе тоже содержит слово Address.
                if ($line -match '^\s*Address(es)?:\s+(\d+\.\d+\.\d+\.\d+)\s*$') {
                    $cand = $Matches[2]
                    if ($cand -like '140.82.*' -or $cand -like '20.*' -or $cand -like '4.*') {
                        return $cand
                    }
                }
            }
        }
    } finally {
        $ErrorActionPreference = $prevEap
    }
    return ''
}

$direct = $false
$ip = $ApiIp
if (-not $ip) {
    $ip = Resolve-ApiIp
}
if ($ip) {
    Write-Host "Адрес api.github.com: $ip"
}

# Проверяем обычный путь; если он не работает — переключаемся на IP.
function Test-ApiDirect {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'SilentlyContinue'
    try {
        $code = & curl.exe -s -o NUL -w "%{http_code}" "https://api.github.com/zen" --max-time 20 2>$null
        return ($code -eq '200')
    } finally {
        $ErrorActionPreference = $prevEap
    }
}

if (-not (Test-ApiDirect)) {
    if (-not $ip) {
        Write-Host 'api.github.com недоступен, а настоящий адрес определить не удалось.' -ForegroundColor Red
        Write-Host 'Задайте его вручную: -ApiIp 140.82.121.6' -ForegroundColor Yellow
        exit 1
    }
    Write-Host 'Обычный путь не работает — хожу напрямую по IP.' -ForegroundColor Yellow
    $direct = $true
}

# ---------------------------------------------------------------- запросы
$tempJson = Join-Path $env:TEMP ("bnd-release-" + [Guid]::NewGuid().ToString('N').Substring(0, 8) + ".json")
$tempResp = Join-Path $env:TEMP ("bnd-resp-" + [Guid]::NewGuid().ToString('N').Substring(0, 8) + ".json")

function Invoke-Gh {
    param(
        [string]$Url,
        [string]$Method = 'GET',
        [string]$BodyFile = '',
        [string]$ContentType = 'application/json; charset=utf-8'
    )

    $curlArgs = @('-sS', '-X', $Method, '-H', "Authorization: Bearer $token",
              '-H', 'Accept: application/vnd.github+json',
              '-H', 'X-GitHub-Api-Version: 2022-11-28',
              '-H', 'User-Agent: BackupDotNet-release',
              '--max-time', '300',
              '-o', $tempResp)

    if ($direct) {
        $curlArgs += @('--resolve', "api.github.com:443:$ip")
    }
    if ($BodyFile) {
        $curlArgs += @('-H', "Content-Type: $ContentType", '--data-binary', "@$BodyFile")
    }
    $curlArgs += @('-w', '%{http_code}', $Url)

    # Ответ пишем в файл и читаем как UTF-8: если ловить вывод curl в
    # переменную, PowerShell декодирует его кодовой страницей консоли, и
    # кириллица в теле превращается в мусор.
    $code = & curl.exe @curlArgs 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "curl: $code"
    }
    $text = ''
    if (Test-Path $tempResp) {
        $text = [System.IO.File]::ReadAllText($tempResp, [System.Text.Encoding]::UTF8)
    }
    return @{ Code = [int]("$code".Trim()); Body = $text }
}

# ---------------------------------------------------------------- файлы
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
# Читаем файл, а не Get-Content: тот возвращает строку с note-свойствами
# (PSPath, ReadCount), и ConvertTo-Json сериализует их вместо текста —
# в тело релиза попадает мусор вида {"value" => "..."}. Заодно срезаем BOM.
$notes = [System.IO.File]::ReadAllText($notesPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)

# ---------------------------------------------------------------- релиз
$release = $null
$existing = Invoke-Gh "https://api.github.com/repos/$repo/releases/tags/$tag"
if ($existing.Code -eq 200) {
    $release = $existing.Body | ConvertFrom-Json
    Write-Host "Релиз $tag уже существует — догружаю недостающие файлы."
} elseif ($existing.Code -eq 404) {
    Write-Host "Создаю релиз $tag ..."
    $payload = @{
        tag_name   = $tag
        name       = "BackupDotNet $Version"
        body       = $notes
        draft      = [bool]$Draft
        prerelease = $false
    } | ConvertTo-Json -Depth 3
    # Пишем без BOM: GitHub не примет JSON с BOM в начале.
    [System.IO.File]::WriteAllText($tempJson, $payload, (New-Object System.Text.UTF8Encoding($false)))
    $created = Invoke-Gh "https://api.github.com/repos/$repo/releases" 'POST' $tempJson
    if ($created.Code -ne 201) {
        throw "не удалось создать релиз (HTTP $($created.Code)): $($created.Body)"
    }
    $release = $created.Body | ConvertFrom-Json
} else {
    throw "неожиданный ответ при проверке релиза (HTTP $($existing.Code)): $($existing.Body)"
}

# ---------------------------------------------------------------- загрузка
$have = @{}
foreach ($asset in $release.assets) {
    $have[$asset.name] = $true
}

$uploadBase = ($release.upload_url -split '\{')[0]
foreach ($a in $assets) {
    if ($have.ContainsKey($a.Name)) {
        Write-Host "  $($a.Name) — уже загружен"
        continue
    }
    Write-Host "  загружаю $($a.Name) ..."
    $encoded = [System.Uri]::EscapeDataString($a.Name)
    $res = Invoke-Gh ($uploadBase + "?name=$encoded") 'POST' $a.Path 'application/octet-stream'
    if ($res.Code -ne 201) {
        throw "не удалось загрузить $($a.Name) (HTTP $($res.Code)): $($res.Body)"
    }
    $up = $res.Body | ConvertFrom-Json
    # Сверяем размер с локальным: молча загруженный обрезанный файл хуже,
    # чем ошибка при загрузке — его никто не заметит до установки.
    $localSize = (Get-Item $a.Path).Length
    if ($up.size -ne $localSize) {
        throw "размер $($a.Name) на GitHub ($($up.size)) не совпал с локальным ($localSize)"
    }
    Write-Host ("    {0} — {1:N1} МБ" -f $up.name, ($up.size / 1MB))
}

# ---------------------------------------------------------------- проверка
# Скачиваем загруженное через API (не через веб-ссылку: та отдаёт кэш CDN)
# и сверяем хеши. Так сразу видно, что на релизе лежит именно эта сборка.
if ($Verify) {
    Write-Host ''
    Write-Host 'Проверяю загруженные файлы ...'
    $tmpDownload = Join-Path $env:TEMP ("bnd-verify-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $tmpDownload | Out-Null
    $relNow = (Invoke-Gh "https://api.github.com/repos/$repo/releases/tags/$tag").Body | ConvertFrom-Json
    foreach ($a in $assets) {
        $asset = $relNow.assets | Where-Object { $_.name -eq $a.Name } | Select-Object -First 1
        if (-not $asset) {
            throw "файл $($a.Name) не найден в релизе после загрузки"
        }
        $dest = Join-Path $tmpDownload $a.Name
        $curlArgs = @('-sS', '-L', '-o', $dest,
                      '-H', "Authorization: Bearer $token",
                      '-H', 'Accept: application/octet-stream',
                      '-H', 'User-Agent: BackupDotNet-release',
                      '--max-time', '600')
        if ($direct) {
            $curlArgs += @('--resolve', "api.github.com:443:$ip")
        }
        $curlArgs += "https://api.github.com/repos/$repo/releases/assets/$($asset.id)"
        & curl.exe @curlArgs 2>$null | Out-Null
        $remoteHash = (Get-FileHash $dest -Algorithm SHA256).Hash
        $localHash = (Get-FileHash $a.Path -Algorithm SHA256).Hash
        if ($remoteHash -eq $localHash) {
            Write-Host "  $($a.Name) — хеш совпал"
        } else {
            throw "хеш $($a.Name) не совпал: на GitHub $remoteHash, локально $localHash"
        }
    }
    Remove-Item $tmpDownload -Recurse -Force -ErrorAction SilentlyContinue
}

Remove-Item $tempJson -Force -ErrorAction SilentlyContinue

Write-Host ''
Write-Host "Готово: $($release.html_url)" -ForegroundColor Green
if ($Draft) {
    Write-Host 'Релиз создан как черновик — опубликуйте его в интерфейсе GitHub.' -ForegroundColor Yellow
}
