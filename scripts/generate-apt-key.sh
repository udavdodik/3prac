#!/usr/bin/env bash
# Генерация GPG-ключа, которым Nexus подписывает метаданные APT-репозитория.
# Ключи кладутся в /keys (примонтированный каталог): apt-private.asc / apt-public.asc
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get update -y >/dev/null 2>&1
apt-get install -y --no-install-recommends gnupg >/dev/null 2>&1

export GNUPGHOME=/tmp/gpg
mkdir -p "$GNUPGHOME"
chmod 700 "$GNUPGHOME"

cat > /tmp/keyparams <<'EOF'
%echo Generating SysPulse APT signing key
Key-Type: RSA
Key-Length: 3072
Name-Real: SysPulse APT Signing Key
Name-Email: devops@example.com
Expire-Date: 0
%no-protection
%commit
%echo done
EOF

gpg --batch --gen-key /tmp/keyparams >/dev/null 2>&1
gpg --batch --armor --export-secret-keys > /keys/apt-private.asc
gpg --batch --armor --export > /keys/apt-public.asc
ls -l /keys
