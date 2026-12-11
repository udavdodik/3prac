<#
.SYNOPSIS
  Автоподготовка Nexus 3 (hosted APT) для Практики №5.
.DESCRIPTION
  Идемпотентный скрипт (можно запускать повторно):
    1. Поднимает контейнер Nexus 3, если он ещё не запущен.
    2. Принимает EULA Community Edition и обязательный telemetry-acknowledgement.
    3. Включает anonymous read - иначе apt-клиент получает 401 на индексы.
    4. Генерирует GPG-ключ для подписи метаданных репозитория (если его ещё нет).
    5. Создаёт/обновляет hosted APT-репозиторий: distribution=stable, component=main, deploy policy=ALLOW.
    6. Создаёт роль apt-deployers и пользователя deployer с правом публикации пакетов.
    7. Кладёт публичный ключ в scripts/apt-key/syspulse-apt.gpg.asc (для signed-by).
    8. Печатает значения, которые нужно завести в GitHub Secrets.
#>
[CmdletBinding()]
param(
    [string]$NexusContainer = 'nexus',
    [string]$NexusImage     = 'sonatype/nexus3:3.99.2',
    [string]$NexusPort      = '8081',
    [string]$RepoName       = 'syspulse',
    [string]$Distribution   = 'stable',
    [string]$Component      = 'main',
    [string]$DeployUser     = 'deployer',
    [string]$KeyDir         = (Join-Path $env:USERPROFILE '.nexus-apt'),
    [string]$AdminPassword  = '',
    [switch]$Recreate
)

$ErrorActionPreference = 'Stop'
$base = "http://localhost:$NexusPort"
$repoDir = Split-Path -Parent $PSScriptRoot

function Write-Step([string]$m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok([string]$m)   { Write-Host "    OK: $m" -ForegroundColor Green }
function Write-Warn([string]$m) { Write-Host "    !! $m" -ForegroundColor Yellow }

function Escape-Json([string]$s) {
    $s = $s -replace '\\', '\\\\'
    $s = $s -replace '"', '\"'
    $s = $s -replace "`r`n", '\n'
    $s = $s -replace "`n", '\n'
    return $s
}

function Get-HttpCode([string]$url, [string[]]$extra) {
    $curlArgs = @('-s', '-o', 'NUL', '-w', '%{http_code}') + $extra + @($url)
    return (& curl.exe @curlArgs)
}

function Invoke-NexusJson([string]$method, [string]$url, [string]$json, $auth) {
    try {
        Invoke-WebRequest -Method $method -Uri $url -Headers $auth -ContentType 'application/json' -Body $json -UseBasicParsing | Out-Null
        return $true
    } catch {
        return $false
    }
}

# ── 1. Контейнер Nexus ─────────────────────────────────────────────
Write-Step "Проверяю контейнер Nexus: $NexusContainer"
$running = docker ps --filter "name=^/$NexusContainer$" --format '{{.Names}}'
if ($Recreate -and $running) {
    Write-Step 'Пересоздаю контейнер (-Recreate)'
    docker rm -f $NexusContainer | Out-Null
    $running = $null
}
if (-not $running) {
    Write-Step "Запускаю Nexus 3 ($NexusImage), первый старт ~1-2 минуты"
    docker rm -f $NexusContainer 2>&1 | Out-Null
    docker run -d --name $NexusContainer --restart unless-stopped -p "${NexusPort}:8081" -v nexus-data:/nexus-data $NexusImage | Out-Null
}

Write-Step 'Жду готовности REST API'
$ready = $false
for ($i = 0; $i -lt 120; $i++) {
    Start-Sleep -Seconds 5
    if ((Get-HttpCode "$base/service/rest/v1/status") -eq '200') { $ready = $true; break }
}
if (-not $ready) { throw "Nexus не поднялся за 10 минут. Смотрите: docker logs $NexusContainer" }
Write-Ok "Nexus отвечает на $base"

# ── 2. Пароль администратора ────────────────────────────────────────
if (-not $AdminPassword) {
    $AdminPassword = (docker exec $NexusContainer cat /nexus-data/admin.password 2>$null | Out-String).Trim()
}
if (-not $AdminPassword) {
    throw 'Не найден начальный пароль админа: запустите Nexus с -e NEXUS_SECURITY_INITIAL_PASSWORD=... или передайте -AdminPassword'
}
$auth = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("admin:$AdminPassword")) }

# ── 3. EULA + telemetry ──────────────────────────────────────────────
Write-Step 'Проверяю EULA Community Edition'
$eulaRaw = Join-Path $env:TEMP 'nexus_eula_raw.json'
curl.exe -s --user "admin:$AdminPassword" -o $eulaRaw "$base/service/rest/v1/system/eula"
$eulaText = [System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($eulaRaw))
if ($eulaText -match '"accepted"\s*:\s*false') {
    # текст лицензии Nexus требует вернуть байт-в-байт, иначе 500 Invalid EULA disclaimer
    $eulaNew = $eulaText -replace '"accepted"\s*:\s*false', '"accepted" : true'
$eulaPost = Join-Path $env:TEMP 'nexus_eula_post.json'
    [System.IO.File]::WriteAllBytes($eulaPost, [System.Text.Encoding]::UTF8.GetBytes($eulaNew))
    $code = Get-HttpCode "$base/service/rest/v1/system/eula" @('-X', 'POST', '-H', 'Content-Type: application/json', '--data-binary', ("@" + $eulaPost))
    if ($code -eq '204') { Write-Ok 'EULA принят' } else { throw "Не удалось принять EULA (HTTP $code)" }
} else { Write-Ok 'EULA уже принят' }

Write-Step 'Подтверждаю обязательную телеметрию'
if (Invoke-NexusJson 'POST' "$base/service/rest/v1/system/mandatory-telemetry-acknowledgement" '{"acknowledgement":true}' $auth) {
    Write-Ok 'telemetry acknowledged'
} else { Write-Warn 'не удалось подтвердить телеметрию' }

# ── 4. Anonymous read ───────────────────────────────────────────────
Write-Step "Включаю anonymous read для репозитория $RepoName"
$anon = Invoke-RestMethod -Uri "$base/service/rest/v1/security/anonymous" -Headers $auth
if (-not $anon.enabled) {
    if (Invoke-NexusJson 'PUT' "$base/service/rest/v1/security/anonymous" '{"enabled":true,"userId":"anonymous","realmName":"NexusAuthorizingRealm","host":"0.0.0.0"}' $auth) {
        Write-Ok 'anonymous access включён'
    } else { Write-Warn 'не удалось включить anonymous' }
} else { Write-Ok 'anonymous access уже включён' }

# ── 5. GPG-ключ для подписи метаданных ──────────────────────────────
New-Item -ItemType Directory -Force -Path $KeyDir | Out-Null
$privPath = Join-Path $KeyDir 'apt-private.asc'
$pubPath  = Join-Path $KeyDir 'apt-public.asc'
if (-not (Test-Path $privPath)) {
    Write-Step 'Генерирую GPG-ключ для подписи метаданных репозитория'
$genScript = Join-Path $PSScriptRoot 'generate-apt-key.sh'
    docker rm -f nexus-keygen 2>&1 | Out-Null
    $genCid = docker create -v ($KeyDir + ':/keys') debian:stable-slim bash /gen.sh
    docker cp $genScript ($genCid + ':/gen.sh') | Out-Null
    docker start -a $genCid | Out-Null
    docker rm $genCid | Out-Null
    Write-Ok "ключ сохранён: $privPath"
} else { Write-Ok "GPG-ключ уже есть: $privPath" }

$priv = (Get-Content $privPath -Raw -Encoding UTF8) -replace "`r`n", "`n"

# ── 6. Hosted APT-репозиторий ───────────────────────────────────────
Write-Step "Создаю/обновляю hosted APT-репозиторий $RepoName (distribution=$Distribution, component=$Component)"
$repoJson = '{' +
    '"name":"' + $RepoName + '",' +
    '"online":true,' +
    '"storage":{"blobStoreName":"default","strictContentTypeValidation":true,"writePolicy":"ALLOW"},' +
    '"cleanup":null,' +
    '"apt":{"distribution":"' + $Distribution + '","components":["' + $Component + '"]},' +
    '"aptSigning":{"keypair":"' + (Escape-Json $priv) + '","passphrase":""}' +
    '}'
$repoUrl = "$base/service/rest/v1/repositories/apt/hosted/$RepoName"
if ((Get-HttpCode $repoUrl @('--user', "admin:$AdminPassword")) -eq '200') {
    if (Invoke-NexusJson 'PUT' $repoUrl $repoJson $auth) { Write-Ok 'репозиторий обновлён' } else { throw 'не удалось обновить репозиторий' }
} else {
    if (Invoke-NexusJson 'POST' "$base/service/rest/v1/repositories/apt/hosted" $repoJson $auth) { Write-Ok 'репозиторий создан' } else { throw 'не удалось создать репозиторий' }
}

# ── 7. Роль и пользователь для публикации ───────────────────────────
Write-Step "Настраиваю роль apt-deployers и пользователя $DeployUser"
$privs = '["nx-repository-view-apt-' + $RepoName + '-add","nx-repository-view-apt-' + $RepoName + '-read","nx-repository-view-apt-' + $RepoName + '-browse"]'
$roleBody = '{"id":"apt-deployers","name":"apt-deployers","description":"Deploy .deb packages into hosted APT repository ' + $RepoName + '","privileges":' + $privs + ',"roles":[]}'
$roleUrl = "$base/service/rest/v1/security/roles"
$roleIdUrl = "$roleUrl/apt-deployers"
if ((Get-HttpCode $roleIdUrl @('--user', "admin:$AdminPassword")) -eq '200') {
    if (Invoke-NexusJson 'PUT' $roleIdUrl $roleBody $auth) { Write-Ok 'роль apt-deployers обновлена' } else { throw 'не удалось обновить роль' }
} else {
    if (Invoke-NexusJson 'POST' $roleUrl $roleBody $auth) { Write-Ok 'роль apt-deployers создана' } else { throw 'не удалось создать роль' }
}

$passFile = Join-Path $KeyDir 'deployer-password.txt'
$deployPass = ''
if (Test-Path $passFile) { $deployPass = (Get-Content $passFile -Raw).Trim() }
if (-not $deployPass) {
    $deployPass = 'Deploy-' + [Guid]::NewGuid().ToString('N').Substring(0,16)
    [System.IO.File]::WriteAllText($passFile, $deployPass, (New-Object System.Text.UTF8Encoding($false)))
}
$userBody = '{' +
    '"userId":"' + $DeployUser + '",' +
    '"firstName":"CI","lastName":"Deployer","emailAddress":"devops@example.com",' +
    '"password":"' + (Escape-Json $deployPass) + '",' +
    '"roles":["apt-deployers"],"status":"active","source":"default"' +
    '}'
$userUrl = "$base/service/rest/v1/security/users/$DeployUser"
# PUT обновляет существующего пользователя, POST создаёт нового - пробуем по очереди.
if (Invoke-NexusJson 'PUT' $userUrl $userBody $auth) {
    Write-Ok "пользователь $DeployUser обновлён"
} elseif (Invoke-NexusJson 'POST' "$base/service/rest/v1/security/users" $userBody $auth) {
    Write-Ok "пользователь $DeployUser создан"
} else { throw 'не удалось создать/обновить пользователя' }

# ── 8. Публичный ключ в репозиторий (для signed-by) ──────────────────
$keyTargetDir = Join-Path $repoDir 'scripts/apt-key'
New-Item -ItemType Directory -Force -Path $keyTargetDir | Out-Null
$keyTarget = Join-Path $keyTargetDir 'syspulse-apt.gpg.asc'
Copy-Item $pubPath $keyTarget -Force
Write-Ok "публичный ключ: $keyTarget"

# ── 9. Что завести в GitHub Secrets ──────────────────────────────────
Write-Host ''
Write-Host '================ GitHub Secrets ================' -ForegroundColor Green
Write-Host "NEXUS_HOST      = localhost   (хост Nexus, доступный с раннера)"
Write-Host "NEXUS_USER      = $DeployUser"
Write-Host "NEXUS_PASSWORD  = $deployPass"
Write-Host ''
Write-Host "APT-источник для клиента: $base/repository/$RepoName/ $Distribution $Component"
Write-Host 'Внутри контейнера Ubuntu адрес раннера: host.docker.internal (vars.NEXUS_APT_HOST)'
Write-Host ''
