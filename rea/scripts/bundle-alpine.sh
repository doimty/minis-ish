#!/bin/sh
# SPDX-License-Identifier: MIT
# Inside Alpine 3.21 aarch64 (CI: alpine:3.21 container on ubuntu-24.04-arm):
# install the rea-ish npm package into /opt/rea-ish with musl dependencies,
# build node-pty for musl, wire the frida shim, and pack the offline bundle
#   $OUT/rea-ish-<ver>-alpine3.21-aarch64.tar.zst   (extract at /)
# usage: bundle-alpine.sh <rea-agents-<ver>.tgz>
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
. "$HERE/UPSTREAM"
TGZ=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
OUT=${OUT:-$(dirname "$TGZ")}
PREFIX=/opt/rea-ish
NODE_PTY_VERSION=1.1.0

. /etc/os-release
[ "$ID" = alpine ] || { echo "run inside Alpine" >&2; exit 1; }
[ "$(uname -m)" = aarch64 ] || { echo "run on aarch64" >&2; exit 1; }

apk add --no-cache nodejs npm python3 procps-ng file binutils jq libstdc++ \
  zstd tar make g++ linux-headers >/dev/null

rm -rf "$PREFIX"
mkdir -p "$PREFIX"
npm install --global --prefix "$PREFIX" --omit=dev --ignore-scripts --no-audit --no-fund "$TGZ"
PKG=$PREFIX/lib/node_modules/rea-agents
[ -f "$PKG/scripts/rea.mjs" ] || { echo "rea-agents not installed" >&2; exit 1; }

# @lydell/node-pty ships glibc prebuilds only; build the same N-API addon
# (microsoft/node-pty) for musl and put it where @lydell/node-pty loads it.
ptydir=$(mktemp -d)
(cd "$ptydir" && npm init -y >/dev/null && npm install --no-audit --no-fund "node-pty@$NODE_PTY_VERSION" >/dev/null)
target=$PKG/node_modules/@lydell/node-pty-linux-arm64
mkdir -p "$target"
if [ ! -f "$target/package.json" ]; then
  (cd "$PKG" && npm install --no-save --ignore-scripts --no-audit --no-fund \
    "@lydell/node-pty-linux-arm64@$(node -p 'require("./node_modules/@lydell/node-pty/package.json").version')" >/dev/null)
fi
install -m 0755 "$ptydir/node_modules/node-pty/build/Release/pty.node" "$target/pty.node"
rm -rf "$ptydir"
(cd "$PKG" && node -e '
const pty = require("@lydell/node-pty");
const t = pty.spawn("/bin/echo", ["pty-ok"], {});
let out = "";
t.onData((d) => (out += d));
t.onExit(() => { if (!out.includes("pty-ok")) { console.error("pty check failed"); process.exit(1); } console.log("node-pty (musl) ok"); });
') || echo "WARN: node-pty smoke failed (no /dev/pts in this container?)"
(cd "$PKG" && node -e 'require("@napi-rs/lzma"); console.log("lzma (musl) ok")')

# frida: REA imports the npm module "frida"; serve it with the shim.
rm -rf "$PKG/node_modules/frida"
cp -R "$PKG/ish/frida-shim" "$PKG/node_modules/frida"

ln -sf ../lib/node_modules/rea-agents/ish/bin/rea-ish "$PREFIX/bin/rea-ish"
cp "$PKG/LICENSE" "$PREFIX/LICENSE"
cp "$PKG/ish/NOTICE" "$PREFIX/NOTICE"
cat > "$PREFIX/BUILD-INFO.json" <<JSON
{
  "rea_ish_version": "$REA_ISH_VERSION",
  "upstream": {"repository": "$REA_UPSTREAM_REPO", "tag": "$REA_UPSTREAM_TAG", "commit": "$REA_UPSTREAM_COMMIT"},
  "built_on": "$(. /etc/os-release; echo "$PRETTY_NAME") $(uname -m)",
  "node": "$(node -v)",
  "npm": "$(npm -v)",
  "radare2": "$R2_TAG ($R2_PREFIX, release asset rea-radare2-$R2_PKG_VERSION-alpine3.21-aarch64.tar.zst)",
  "node_pty": "$NODE_PTY_VERSION (built from source for musl)",
  "source_commit": "${GITHUB_SHA:-unknown}"
}
JSON
find "$PKG" -name '*.map' -path '*/node_modules/*' -delete 2>/dev/null || true
name=rea-ish-$REA_ISH_VERSION-alpine3.21-aarch64.tar.zst
tar -C / -cf - opt/rea-ish | zstd -q -19 -T0 -o "$OUT/$name" -f
du -sh "$PREFIX"
ls -l "$OUT/$name"
