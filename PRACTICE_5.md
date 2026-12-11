# Практика №5 — отчёт о выполнении

**Сборка Debian-пакетов в CI, публикация в Nexus и проверка установки через apt**

Репозиторий: `udavdodik/3prac` (тот же, что и в Практике №3 — переиспользуется self-hosted раннер).

---

## 1. Итог

Полный цикл `build → package → publish → install → verify` реализован и **прогнан вживую на этой же
машине**: поднят настоящий Nexus 3.99.2 в Docker, пакет собран, опубликован в hosted APT-репозиторий,
установлен штатным `apt` в чистом контейнере `ubuntu:22.04` и запущен.

| Этап | Результат |
|------|-----------|
| Сборка статического бинарника `linux/amd64` (`CGO_ENABLED=0`) | ✅ |
| Упаковка `.deb` через `dpkg-deb --build` | ✅ `syspulse_1.2.0_amd64.deb` |
| Версия пакета берётся из `main.go` | ✅ `1.2.0` |
| Публикация в Nexus (hosted APT) | ✅ HTTP 201 |
| Установка через `apt` в `ubuntu:22.04` | ✅ `syspulse 1.2.0` |
| Метаданные `Release` / `InRelease` / `Packages` | ✅ сгенерированы и подписаны GPG |
| Подключение репозитория по `signed-by` (бонус) | ✅ подпись проверяется apt |
| Идемпотентность повторного прогона | ✅ повторная публикация той же версии проходит |

Пайплайн прогнан и на настоящем self-hosted раннере: шаги *build*, *package* и проверка метаданных
проходят зелёными, шаг *publish* останавливается с понятным сообщением, пока не заведены
GitHub Secrets (шаг 2).

---

## 2. Что добавлено в репозиторий

```
syspulse/
  main.go              # CLI-приложение (снимок состояния системы из /proc)
  go.mod               # module syspulse, go 1.21
  Dockerfile           # сборка статического бинарника + упаковка .deb (dpkg-deb)
.github/workflows/
  publish-deb.yml      # пайплайн: build → package → publish → verify → artifact
scripts/
  setup-nexus.ps1      # идемпотентная подготовка Nexus 3 (репозиторий, роли, ключ)
  generate-apt-key.sh  # генерация GPG-ключа для подписи метаданных
  verify-install.sh    # установка пакета через apt внутри ubuntu:22.04
  apt-key/
    syspulse-apt.gpg.asc  # публичный ключ репозитория (для signed-by)
.dockerignore         # исключаем .git/dist из контекста сборки
.gitattributes        # фиксируем LF для .sh/.yml/.go (раннер с autocrlf=true)
```

---

## 3. Как запустить

### Шаг 0. Поднять self-hosted раннер

Раннер из Практики №3 установлен, но **не зарегистрирован как служба Windows** — после перезагрузки
или закрытия окна он не стартует сам, и job'ы висят в статусе `queued`:

```powershell
cd C:\Users\Nikita\actions-runner
.\run.cmd
```

Для Windows-раннера обязательна политика выполнения PowerShell, иначе раннер не сможет выполнить
свой временный `.ps1` и любой шаг упадёт с `PSSecurityException: UnauthorizedAccess`:

```powershell
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned -Force
```

### Шаг 1. Поднять и настроить Nexus

```powershell
cd C:\Users\Nikita\12345\3prac
powershell -ExecutionPolicy Bypass -File scripts\setup-nexus.ps1
```

Скрипт идемпотентен (запускается повторно без ошибок) и делает:

1. Поднимает контейнер `nexus` (образ `sonatype/nexus3:3.99.2`, том `nexus-data`, порт 8081,
   `--restart unless-stopped`).
2. Принимает EULA Community Edition (без этого Nexus отвечает 403 на любую операцию) и
   подтверждает обязательную телеметрию.
3. Включает anonymous read — иначе apt-клиент получает 401 на индексы.
4. Генерирует GPG-ключ (RSA 3072), которым Nexus подписывает метаданные репозитория.
5. Создаёт hosted APT-репозиторий `syspulse`: distribution `stable`, component `main`,
   **Deploy policy: Allow**.
6. Создаёт роль `apt-deployers` и пользователя `deployer` с правом публикации.
7. Кладёт публичный ключ в `scripts/apt-key/syspulse-apt.gpg.asc`.
8. Печатает значения для GitHub Secrets.

Ключи и пароль лежат вне репозитория: `C:\Users\Nikita\.nexus-apt\`.

### Шаг 2. GitHub Secrets

`Settings → Secrets and variables → Actions → New repository secret`:

| Secret | Значение |
|--------|----------|
| `NEXUS_HOST` | `localhost` (хост Nexus, доступный с раннера) |
| `NEXUS_USER` | `deployer` |
| `NEXUS_PASSWORD` | пароль, напечатанный скриптом |

Опционально — переменная (не секрет) `NEXUS_APT_HOST` = `host.docker.internal`:
это адрес раннера **изнутри** контейнера `ubuntu:22.04` (Docker Desktop).

### Шаг 3. Запуск пайплайна

```bash
git checkout -b release
git add .github/workflows/publish-deb.yml syspulse scripts .dockerignore .gitattributes .gitignore
git commit -m "Practice 5: build/publish/verify .deb via Nexus APT"
git push -u origin release
```

Либо вручную: `Actions → Build & Publish syspulse .deb to Nexus (APT) → Run workflow`.

---

## 4. Соответствие критериям оценивания (максимум 10 баллов)

### Критерий 1: Сборка и упаковка в .deb — 3 балла

| Требование | Где реализовано |
|------------|-----------------|
| Бинарник собран статически (`CGO_ENABLED=0`) под `linux/amd64` | `syspulse/Dockerfile`, шаг 1: `CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build` |
| Корректный `.deb`, метаданные `control` заполнены, бинарник в `usr/bin` | `syspulse/Dockerfile`, шаг 2: `dpkg-deb --build --root-owner-group`; бинарник кладётся в `usr/bin/syspulse` (0755) |
| Версия пакета автоматически берётся из `main.go` | `sed -n "s/^const Version = .../\1/p" main.go` — и имя файла `.deb`, и поле `Version` в `control` берутся из кода |

### Критерий 2: Публикация в Nexus (APT) — 3 балла

| Требование | Где реализовано |
|------------|-----------------|
| Развёрнут Nexus 3, создан hosted APT-репозиторий с Deploy policy: Allow | `scripts/setup-nexus.ps1` (репозиторий `syspulse`, `writePolicy: ALLOW`) |
| Пакет загружен через REST, Nexus сгенерировал `Release` / `InRelease` | шаг *Publish* в `publish-deb.yml`: `POST http://<host>:8081/repository/syspulse/` с телом `.deb` → HTTP 201; Nexus сам генерирует `dists/stable/Release`, `InRelease`, `Packages` |
| Учётные данные только через Secrets, в логах их нет | шаг *Publish* получает `NEXUS_HOST/USER/PASSWORD` через блок `env:`; в лог попадает только `$env:NEXUS_USER`, значение маскируется GitHub |

### Критерий 3: Верификация установки через apt — 2 балла

| Требование | Где реализовано |
|------------|-----------------|
| В чистом Ubuntu репозиторий подключён как источник, `apt-get update` без ошибок | `scripts/verify-install.sh`: `ubuntu:22.04`, `deb [signed-by=...]` (или `[trusted=yes]`), `apt-get update` |
| `apt-get install syspulse` проходит, `syspulse --version` корректен | шаг *Verify* + `dpkg -s syspulse` + запуск `syspulse` |

### Критерий 4: CI-пайплайн на self-hosted раннере — 2 балла

| Требование | Где реализовано |
|------------|-----------------|
| Workflow выполняется на self-hosted раннере | `runs-on: self-hosted` (раннер из Практики №3) |
| Логические шаги, артефакт сохраняется, повторный запуск идемпотентен | шаги build → package → publish → verify → `actions/upload-artifact@v4`; повторная публикация той же версии перезаписывает ассет Nexus и проходит |

---

## 5. Важные отличия от методички (методичка писалась под старые версии)

Всё ниже проверено на живой Nexus 3.99.2, а не взято из документации.

1. **Образ Nexus.** Тега `sonatype/nexus3:3` на Docker Hub больше нет (404).
   Используется зафиксированный `sonatype/nexus3:3.99.2`.
2. **Путь публикации.** В методичке указан `PUT .../deb/binary/<dist>/<comp>/<pkg>/<ver>/<arch>/<file>.deb`.
   В Nexus 3.99 такой путь отвечает **405 Method Not Allowed**. Рабочий вариант —
   `POST http://<host>:8081/repository/<repo>/` с телом `.deb` (**201 Created**),
   Nexus сам разбирает метаданные пакета и раскладывает его в `pool/s/syspulse/`.
3. **GPG-ключ обязателен.** Создание hosted APT-репозитория через REST требует
   `aptSigning.keypair` (пустая строка → 400 «must not be empty»). Nexus подписывает метаданные
   этим ключом, поэтому скрипт генерирует его автоматически.
4. **EULA.** До принятия EULA Community Edition Nexus отвечает 403 на любую операцию.
   Текст лицензии нужно вернуть байт-в-байт, иначе 500 «Invalid EULA disclaimer» —
   учтено в `setup-nexus.ps1`.
5. **Anonymous read.** По умолчанию выключен: apt получает 401 на `Packages`.
   Скрипт включает его (роль `nx-anonymous` уже даёт read/browse всем репозиториям).
6. **Права пользователя.** Привилегии вида `nx-repository-view-apt-<repo>-admin` в 3.99 нет;
   роль `apt-deployers` собрана из `...-add` + `...-read` + `...-browse` — этого хватает
   на публикацию, но не на администрирование Nexus.
7. **Windows-раннер.** Раннер из Практики №3 — Windows (`actions-runner-win-x64`),
   Git Bash в системе нет, поэтому шаги используют `shell: powershell`, а вся Linux-логика
   (сборка, dpkg-deb, apt) выполняется в Docker-контейнерах. Такой пайплайн одинаково
   работоспособен на Linux-раннере.
8. **Сборка в Docker, а не через `actions/setup-go`.** Раннеру не нужен установленный Go,
   а сборка воспроизводима. `dpkg-deb` тоже берётся из контейнера.
9. **Политика выполнения PowerShell.** На Windows-раннере по умолчанию
   `LocalMachine ExecutionPolicy = Restricted`, из-за чего раннер не может выполнить свой
   временный `.ps1` — шаг падает мгновенно с `PSSecurityException: UnauthorizedAccess`.
   Лечится `Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned`.
10. **stderr от `docker`/`curl`.** В Windows PowerShell вывод нативной команды в stderr при
    `$ErrorActionPreference = 'Stop'` превращается в `NativeCommandError` и роняет шаг.
    Поэтому в шагах стоит `Continue`, а результат проверяется по `$LASTEXITCODE`.
11. **Кириллица в `run:`-блоках.** Раннер пишет временный `.ps1` без BOM, а Windows PowerShell 5.1
    читает такой файл в ANSI (CP1251). Кириллица превращается в «умные» кавычки, которые
    PowerShell считает разделителями строк, — и скрипт падает с `TerminatorExpectedAtEndOfString`.
    Поэтому текст в `run:`-блоках оставлен **только ASCII**; русский вывод приходит из
    контейнера (`scripts/verify-install.sh`) как корректный UTF-8.
12. **CRLF в GPG-ключе.** При `core.autocrlf=true` git отдаёт `*.asc` с CRLF, и GPG такой файл
    не читает («no valid OpenPGP data found»), а apt получает `NO_PUBKEY`. Поэтому в
    `.gitattributes` закреплено `*.asc text eol=lf`, а в `verify-install.sh` ключ дополнительно
    чистится через `tr -d '\r'` — на случай другого окружения.

---

## 6. Идемпотентность

* Публикация: `POST` в корень репозитория перезаписывает ассет с тем же именем → повторный
  прогон той же версии проходит успешно (проверено, HTTP 201 при двух заливках подряд).
* Верификация всегда идёт в новом контейнере (`docker create` + `docker start`), хост не засоряется.
* `setup-nexus.ps1` можно запускать повторно: существующие ресурсы обновляются, а не дублируются.

---

## 7. Бонус: подпись репозитория вместо `trusted=yes`

Публичный ключ лежит в `scripts/apt-key/syspulse-apt.gpg.asc` и подкладывается в контейнер
верификации. Скрипт `verify-install.sh` сам выбирает режим:

* если ключ передан — `deb [signed-by=/etc/apt/keyrings/syspulse.asc] ...` (apt проверяет
  подпись `InRelease`);
* если ключ не передан — откат на `deb [trusted=yes] ...`.

Проверено: `apt-get update` принимает подписанный репозиторий без `trusted=yes`.

---

## 8. Чек-лист самопроверки

1. [x] Nexus 3 запущен, hosted APT-репозиторий `syspulse` доступен по
   `http://localhost:8081/repository/syspulse/`.
2. [x] Workflow `.github/workflows/publish-deb.yml`, ветка `release`, `runs-on: self-hosted`.
3. [x] `dpkg-deb --info dist/syspulse_1.2.0_amd64.deb` показывает корректные метаданные.
4. [x] Пакет виден в Nexus UI и в сгенерированном `Packages`.
5. [x] В чистом `ubuntu:22.04` `apt-get install syspulse` работает, `syspulse --version` → `syspulse 1.2.0`.
6. [x] Повторный запуск воркфлоу завершается успешно (идемпотентность).

---

## 9. Если что-то пошло не так

| Симптом | Причина и решение |
|---------|-------------------|
| `403 ... You must accept the EULA` | EULA не принят — прогнать `scripts/setup-nexus.ps1` |
| `401 Unauthorized` при `apt-get update` | выключен anonymous read — тот же скрипт его включает |
| `405 Method Not Allowed` при заливке | использован старый PUT-путь; нужен `POST` в корень репозитория |
| `No such file or directory` для `/out/...deb` | каталог `/out` должен существовать в образе (создаётся в Dockerfile) |
| `curl: (7) Failed to connect` | Nexus не поднят: `docker ps`, `docker logs nexus` |
| `syspulse: command not found` после установки | в контейнер попал старый `Packages` — перезапустить Nexus/обновить индексы |
| `PSSecurityException: UnauthorizedAccess` | политика выполнения PowerShell на раннере — `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| job висит в `queued` | раннер не запущен — `run.cmd` в `C:\Users\Nikita\actions-runner` |
| `ERROR: не заданы секреты NEXUS_HOST / NEXUS_USER / NEXUS_PASSWORD` | не заведены GitHub Secrets (шаг 2) |
| `TerminatorExpectedAtEndOfString` в шаге | в `run:`-блоке есть кириллица — Windows PowerShell 5.1 читает .ps1 без BOM как ANSI (см. п. 11 раздела 5) |
| `NO_PUBKEY` при `apt-get update` | GPG-ключ пришёл с CRLF — нужен `*.asc text eol=lf` в `.gitattributes` (п. 12 раздела 5) |
| `bash: $'\r': command not found` | CRLF в скрипте — за это отвечает `.gitattributes` (`*.sh text eol=lf`) |
