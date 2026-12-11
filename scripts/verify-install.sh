#!/usr/bin/env bash
# Верификация Практики №5: установка syspulse из Nexus штатным apt
# в чистом контейнере ubuntu:22.04 + запуск утилиты.
#
# Скрипт выполняется ВНУТРИ контейнера:
#   - host.docker.internal — адрес раннера/хоста изнутри контейнера (Docker Desktop)
#   - если рядом лежит /tmp/syspulse-apt.gpg.asc — репозиторий подключается
#     по GPG-подписи (signed-by), иначе используется trusted=yes.
set -euo pipefail

NEXUS_APT_HOST="${NEXUS_APT_HOST:-host.docker.internal}"
NEXUS_REPO="${NEXUS_REPO:-syspulse}"
NEXUS_PORT="${NEXUS_PORT:-8081}"
APT_DIST="${APT_DIST:-stable}"
APT_COMPONENT="${APT_COMPONENT:-main}"

echo "==> APT-источник: ${NEXUS_APT_HOST}:${NEXUS_PORT}/repository/${NEXUS_REPO} ${APT_DIST} ${APT_COMPONENT}"

echo "==> Обновление индексов Ubuntu и установка служебных пакетов"
apt-get update -y
apt-get install -y --no-install-recommends ca-certificates curl

echo "==> Подключение внутреннего APT-репозитория Nexus"
if [ -f /tmp/syspulse-apt.gpg.asc ]; then
  apt-get install -y --no-install-recommends gpgv
  mkdir -p /etc/apt/keyrings
  # git может отдать файл ключа с CRLF (autocrlf=true) - тогда armored-блок не разбирается
  # и apt получает NO_PUBKEY. Вычищаем CR перед установкой ключа.
  tr -d '\r' < /tmp/syspulse-apt.gpg.asc > /etc/apt/keyrings/syspulse.asc
  echo "deb [signed-by=/etc/apt/keyrings/syspulse.asc] http://${NEXUS_APT_HOST}:${NEXUS_PORT}/repository/${NEXUS_REPO}/ ${APT_DIST} ${APT_COMPONENT}" \
    > /etc/apt/sources.list.d/syspulse.list
  echo "    (репозиторий подключён по GPG-подписи, signed-by)"
else
  echo "deb [trusted=yes] http://${NEXUS_APT_HOST}:${NEXUS_PORT}/repository/${NEXUS_REPO}/ ${APT_DIST} ${APT_COMPONENT}" \
    > /etc/apt/sources.list.d/syspulse.list
  echo "    (ключ не передан — подключение через trusted=yes)"
fi
cat /etc/apt/sources.list.d/syspulse.list

echo "==> apt-get update (проверяем, что репозиторий Nexus доступен)"
apt-get update

echo "==> apt-get install -y syspulse"
apt-get install -y syspulse

echo "==> Метаданные установленного пакета"
dpkg -s syspulse | grep -E '^(Package|Version|Architecture)'

echo "==> Запуск syspulse --version"
syspulse --version

echo "==> Запуск syspulse (снимок состояния системы)"
syspulse

echo "==> Проверка пройдена: пакет установлен из Nexus и корректно работает"
