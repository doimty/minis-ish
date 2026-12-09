#!/bin/sh
# SPDX-License-Identifier: MIT
# Inside Alpine 3.21 aarch64 (CI: alpine:3.21 container on ubuntu-24.04-arm),
# after build-radare2.sh in the same container (radare2 $R2_TAG with headers in
# $R2_PREFIX): build the r2ghidra plugin (Ghidra's C++ decompiler as a native
# radare2 core plugin, no JVM) for that radare2 and pack
#   $OUT/rea-r2ghidra-<r2ver>-alpine3.21-aarch64.tar.zst   (extract at /)
# with the plugin in radare2's system plugin dir (r2 -H R2_LIBR_PLUGINS =
# /opt/radare2/lib/radare2/<r2ver>) and the SLEIGH specs for AARCH64, ARM (incl.
# Thumb) and x86 (32/64) in <R2_LIBR_PLUGINS>/r2ghidra_sleigh, where r2ghidra
# looks for them by default. Same -march=armv8-a baseline as radare2.
# usage: build-r2ghidra.sh
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
. "$HERE/UPSTREAM"
OUT=${OUT:-$PWD/out}
WORK=${WORK:-/tmp/r2ghidra-build}

. /etc/os-release
[ "$ID" = alpine ] || { echo "run inside Alpine" >&2; exit 1; }
[ "$(uname -m)" = aarch64 ] || { echo "run on aarch64" >&2; exit 1; }

# r2 plugins must match the radare2 ABI exactly: build against our radare2.
# python3: ghidra-native applies its patches with scripts/apply_patches.py
apk add --no-cache build-base git pkgconf patch linux-headers zstd tar file python3 >/dev/null
[ -x "$R2_PREFIX/bin/radare2" ] && [ -d "$R2_PREFIX/include/libr" ] \
  || { echo "radare2 with headers not in $R2_PREFIX: run build-radare2.sh first" >&2; exit 1; }
export PATH="$R2_PREFIX/bin:$PATH" PKG_CONFIG_PATH="$R2_PREFIX/lib/pkgconfig"
export CFLAGS="-O2 -march=armv8-a" CXXFLAGS="-O2 -march=armv8-a"
command -v r2
r2ver=$(r2 -H R2_VERSION)
[ "$r2ver" = "$R2GHIDRA_R2_VERSION" ] || { echo "radare2 $r2ver != expected $R2GHIDRA_R2_VERSION" >&2; exit 1; }
LIBR_PLUGINS=$(r2 -H R2_LIBR_PLUGINS)
echo "radare2 $r2ver, R2_PREFIX=$(r2 -H R2_PREFIX), R2_LIBR_PLUGINS=$LIBR_PLUGINS, R2_USER_PLUGINS=$(r2 -H R2_USER_PLUGINS)"

rm -rf "$WORK"
mkdir -p "$WORK" "$OUT"
git clone -q --depth 1 -b "$R2GHIDRA_TAG" https://github.com/radareorg/r2ghidra "$WORK/r2ghidra"
cd "$WORK/r2ghidra"
commit=$(git rev-parse HEAD)
[ "$commit" = "$R2GHIDRA_COMMIT" ] || { echo "r2ghidra $R2GHIDRA_TAG is $commit, expected $R2GHIDRA_COMMIT" >&2; exit 1; }
./configure --prefix="$R2_PREFIX"
# only the SLEIGH processors REA-on-iSH needs (upstream's x86arm list)
cp ghidra-processors.txt.x86arm ghidra-processors.txt
cat ghidra-processors.txt
make -j"$(nproc)"
gn_commit=unknown
[ -e subprojects/ghidra-native/.git ] && gn_commit=$(git -C subprojects/ghidra-native rev-parse HEAD)

STAGE=$WORK/stage
rm -rf "$STAGE"
make install DESTDIR="$STAGE"
rm -rf "$STAGE$R2_PREFIX/bin" "$STAGE/usr/bin"   # sleighc: only needed to compile .slaspec files
plug=$STAGE$LIBR_PLUGINS/core_ghidra.so
[ -f "$plug" ] || { echo "core_ghidra.so not at $plug" >&2; find "$STAGE" -type f | head -50 >&2; exit 1; }
strip --strip-unneeded "$plug"
sleigh=$STAGE$LIBR_PLUGINS/r2ghidra_sleigh
ls "$sleigh"/*.sla >/dev/null
DOC=$STAGE/usr/share/doc/rea-r2ghidra
mkdir -p "$DOC"
cp COPYING "$DOC/COPYING.r2ghidra"
for f in LICENSE NOTICE LICENSE.txt NOTICE.txt; do
  [ -f "subprojects/ghidra-native/$f" ] && cp "subprojects/ghidra-native/$f" "$DOC/$f.ghidra-native"
done
cp "$HERE/NOTICE" "$DOC/NOTICE.rea-ish"
cat > "$DOC/BUILD-INFO.json" <<JSON
{
  "r2ghidra": {"repository": "https://github.com/radareorg/r2ghidra", "tag": "$R2GHIDRA_TAG", "commit": "$commit"},
  "ghidra_native": {"repository": "https://github.com/radareorg/ghidra-native", "commit": "$gn_commit"},
  "radare2": "$r2ver", "radare2_prefix": "$R2_PREFIX", "cflags": "$CFLAGS",
  "plugin": "$LIBR_PLUGINS/core_ghidra.so",
  "sleighhome": "$LIBR_PLUGINS/r2ghidra_sleigh",
  "processors": "$(tr '\n' ' ' < ghidra-processors.txt | sed 's/ $//')",
  "built": "$(date -u +%Y-%m-%dT%H:%M:%SZ)", "source": "${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}@${GITHUB_SHA:-local}"
}
JSON
(cd "$STAGE" && find . -type f | sed 's|^\./|/|' | sort > "$DOC/FILES")

NAME=rea-r2ghidra-$r2ver-alpine3.21-aarch64.tar.zst
(cd "$STAGE" && tar --owner=0 --group=0 --numeric-owner -cf - opt usr) | zstd -19 -T0 -q -o "$OUT/$NAME" -f
file "$plug"
du -sh "$plug" "$sleigh"
ls -la "$OUT/$NAME"
echo "processors in sleigh home: $(ls "$sleigh"/*.sla | wc -l) .sla files"
