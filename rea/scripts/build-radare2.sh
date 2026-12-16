#!/bin/sh
# SPDX-License-Identifier: MIT
# Inside Alpine 3.21 aarch64 (CI: alpine:3.21 container on ubuntu-24.04-arm):
# build radare2 $R2_TAG from source against musl and install it to $R2_PREFIX
# (/opt/radare2, with rpath, so it never touches apk's radare2 in /usr), then
# pack the runtime part as
#   $OUT/rea-radare2-<ver>-alpine3.21-aarch64.tar.zst   (extract at /)
# containing /opt/radare2 (bin, lib, share; no headers, no static libs), the
# /usr/local/bin links (r2, radare2, rabin2, ...) and
# /usr/share/doc/rea-radare2/{FILES,BUILD-INFO.json,COPYING*}.
# The full install (headers + pkg-config) stays in $R2_PREFIX of this container
# for build-r2ghidra.sh.
#
# Alpine 3.21 only packages radare2 5.9.8, which is affected by the code
# execution on crafted files fixed in radare2 6.2.2.
#
# Patches: rea/patches/radare2/*.patch are applied in order on top of $R2_TAG
# (git apply, no fuzz); the asset is named after $R2_PKG_VERSION (e.g.
# 6.2.6-p1) and BUILD-INFO.json lists the patches. 0001 is the upstream fix
# e7cd9b8 for CVE-2026-145173 (command execution through r2pipe:// and other
# io URIs in the MAPS of a crafted RPRJ project, radare2 6.1.6-6.2.6).
#
# ish (Minis Root's iSH, an aarch64 emulator) choices:
#   * -march=armv8-a: baseline ISA only (no -march=native / later extensions);
#     everything else is Alpine's default toolchain, the same one whose
#     packages already run on ish.
#   * --without-ptrace-wrap: the ptrace-wrap helper thread only serves iaito's
#     debugger; ish has no ptrace debugger support anyway.
#   * no libuv, no OpenSSL, no system capstone: bundled capstone v5, so the
#     runtime needs only musl (checked: NEEDED in BUILD-INFO.json).
#   * radare2 itself uses no io_uring, seccomp, memfd or userfaultfd (checked in
#     the 6.2.6 source); its sandbox (cfg.sandbox) stays at the default (off).
# usage: build-radare2.sh
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
. "$HERE/UPSTREAM"
OUT=${OUT:-$PWD/out}
WORK=${WORK:-/tmp/radare2-build}

. /etc/os-release
[ "$ID" = alpine ] || { echo "run inside Alpine" >&2; exit 1; }
[ "$(uname -m)" = aarch64 ] || { echo "run on aarch64" >&2; exit 1; }

apk add --no-cache build-base git pkgconf patch linux-headers zstd tar file >/dev/null
if apk info -e radare2 >/dev/null 2>&1; then
  echo "apk radare2 is installed; remove it first (headers would mix)" >&2; exit 1
fi

rm -rf "$WORK" "$R2_PREFIX"
mkdir -p "$WORK" "$OUT"
git clone -q --depth 1 -b "$R2_TAG" https://github.com/radareorg/radare2 "$WORK/radare2"
cd "$WORK/radare2"
commit=$(git rev-parse HEAD)
[ "$commit" = "$R2_COMMIT" ] || { echo "radare2 $R2_TAG is $commit, expected $R2_COMMIT" >&2; exit 1; }
patches=
for p in "$HERE"/patches/radare2/*.patch; do
  [ -e "$p" ] || continue
  git apply --check "$p" || { echo "patch $(basename "$p") does not apply to radare2 $R2_TAG" >&2; exit 1; }
  git apply "$p"
  echo "applied $(basename "$p")"
  patches="$patches${patches:+, }\"$(basename "$p")\""
done

export CFLAGS="-O2 -march=armv8-a -fstack-clash-protection"
./configure --prefix="$R2_PREFIX" --with-rpath --without-ptrace-wrap > "$WORK/configure.log" 2>&1 \
  || { cat "$WORK/configure.log"; exit 1; }
grep -E '^ - (USE_CAPSTONE|USE_PTRACE_WRAP|HAVE_OPENSSL|USE_LIB_ATOMIC|FORCE_LIB_ATOMIC|WANT_QJS|PREFIX) ' "$WORK/configure.log" || true
make -j"$(nproc)" > "$WORK/make.log" 2>&1 || { tail -80 "$WORK/make.log"; exit 1; }
make install > "$WORK/install.log" 2>&1 || { tail -40 "$WORK/install.log"; exit 1; }
cap_commit=bundled
[ -e subprojects/capstone-v5/.git ] && cap_commit="capstone-v5 $(git -C subprojects/capstone-v5 rev-parse HEAD)"

R2=$R2_PREFIX/bin/radare2
"$R2" -v
ver=$("$R2" -H R2_VERSION)
[ "$ver" = "$R2_TAG" ] || { echo "radare2 reports $ver, expected $R2_TAG" >&2; exit 1; }
for v in R2_PREFIX R2_LIBR_PLUGINS R2_USER_PLUGINS R2_LIBDIR; do echo "$v=$("$R2" -H "$v")"; done
# -march=armv8-a: no armv8.1+ instructions are emitted inline. LSE atomics may
# appear only inside libgcc's outline-atomics helpers (__aarch64_*), which pick
# LSE or LL/SC at run time from AT_HWCAP, as in every Alpine aarch64 package.
lse=$(objdump -d "$R2_PREFIX/lib/libr_core.so" "$R2_PREFIX/lib/libr_util.so" | awk '
  /^[0-9a-f]+ <.*>:$/ { fn = $2 } /\t(cas|casa|casal|casl|ldadd|ldaddal|swp|swpal|ldset|ldclr|ldeor)[ \t]/ && fn !~ /__aarch64_/ { n++ }
  END { print n + 0 }')
echo "LSE atomic instructions outside __aarch64_* helpers in libr_core/libr_util: $lse"
[ "$lse" = 0 ] || { echo "armv8.1 LSE instructions emitted inline (check CFLAGS)" >&2; exit 1; }

# runtime tarball
STAGE=$WORK/stage
rm -rf "$STAGE"
mkdir -p "$STAGE${R2_PREFIX%/*}"
cp -a "$R2_PREFIX" "$STAGE$R2_PREFIX"
S=$STAGE$R2_PREFIX
rm -rf "$S/include" "$S/lib/pkgconfig" "$S/share/man" "$S/share/doc"
find "$S/lib" -name '*.a' -delete
rm -f "$S/bin/clang-format-radare2"   # source formatter wrapper (needs clang-format)
# strip ELF files (bins, libs, plugins)
find "$S" -type f | while read -r f; do
  case $(file -b "$f") in ELF*) strip --strip-unneeded "$f" 2>/dev/null || true ;; esac
done
mkdir -p "$STAGE/usr/local/bin"
for b in "$S"/bin/*; do
  n=$(basename "$b")
  ln -s "$R2_PREFIX/bin/$n" "$STAGE/usr/local/bin/$n"
done
DOC=$STAGE/usr/share/doc/rea-radare2
mkdir -p "$DOC"
cp COPYING "$DOC/COPYING.radare2" 2>/dev/null || cp LICENSE* "$DOC/" 2>/dev/null || true
cp "$HERE/NOTICE" "$DOC/NOTICE.rea-ish"
needed=$(for f in "$S"/bin/radare2 "$S"/lib/*.so*; do [ -L "$f" ] || readelf -d "$f" 2>/dev/null | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'; done | sort -u | grep -v '^libr_' | tr '\n' ' ')
cat > "$DOC/BUILD-INFO.json" <<JSON
{
  "radare2": {"repository": "https://github.com/radareorg/radare2", "tag": "$R2_TAG", "commit": "$commit", "capstone": "$cap_commit"},
  "prefix": "$R2_PREFIX",
  "version": "$R2_PKG_VERSION", "patches": [$patches],
  "configure": "--prefix=$R2_PREFIX --with-rpath --without-ptrace-wrap",
  "cflags": "$CFLAGS",
  "needed": "$(echo $needed)",
  "built_on": "$PRETTY_NAME $(uname -m), $(gcc --version | head -1)",
  "built": "$(date -u +%Y-%m-%dT%H:%M:%SZ)", "source": "${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}@${GITHUB_SHA:-local}"
}
JSON
cat "$DOC/BUILD-INFO.json"
(cd "$STAGE" && find . \( -type f -o -type l \) | sed 's|^\./|/|' | sort > "$DOC/FILES")

NAME=rea-radare2-$R2_PKG_VERSION-alpine3.21-aarch64.tar.zst
(cd "$STAGE" && tar --owner=0 --group=0 --numeric-owner -cf - opt usr) | zstd -19 -T0 -q -o "$OUT/$NAME" -f
du -sh "$S" "$S/lib" "$S/bin"
echo "runtime libraries needed (besides libr_*): $needed"
ls -la "$OUT/$NAME"
