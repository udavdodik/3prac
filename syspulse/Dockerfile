# Сборка статического бинарника linux/amd64 и упаковка его в .deb
# Используется образ golang (Debian) — в нём есть и Go, и dpkg-deb.
FROM golang:1.22

COPY syspulse/go.mod syspulse/main.go /src/
WORKDIR /src

# ── 1. Сборка статического бинарника ───────────────────────────────
# Версия пакета берётся из самого исходника (main.go),
# поэтому рассинхронизация версии в .deb и в коде исключена.
RUN set -eux; \
    VER="$(sed -n 's/^const Version = "\([0-9][0-9.]*\)"[[:space:]]*$/\1/p' main.go)"; \
    test -n "$VER"; \
    echo "Version parsed from main.go: $VER"; \
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
    go build -trimpath -ldflags "-s -w" -o /tmp/syspulse .

# ── 2. Подготовка дерева пакета и сборка .deb ─────────────────────
RUN set -eux; \
    VER="$(sed -n 's/^const Version = "\([0-9][0-9.]*\)"[[:space:]]*$/\1/p' main.go)"; \
    mkdir -p /pkg/DEBIAN /pkg/usr/bin /out; \
    install -m 0755 /tmp/syspulse /pkg/usr/bin/syspulse; \
    printf '%s\n' \
      'Package: syspulse' \
      "Version: $VER" \
      'Section: utils' \
      'Priority: optional' \
      'Architecture: amd64' \
      'Maintainer: DevOps Team <devops@example.com>' \
      'Description: Lightweight CLI tool for a system health snapshot' \
      ' Reads /proc and reports uptime, load average and memory info.' \
      'Depends: libc6 (>= 2.17)' \
      > /pkg/DEBIAN/control; \
    dpkg-deb --build --root-owner-group /pkg "/out/syspulse_${VER}_amd64.deb"; \
    echo "--- dpkg-deb --info ---"; \
    dpkg-deb --info "/out/syspulse_${VER}_amd64.deb"; \
    echo "--- dpkg-deb --contents ---"; \
    dpkg-deb --contents "/out/syspulse_${VER}_amd64.deb"
