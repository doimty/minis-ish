#!/bin/sh
# SPDX-License-Identifier: MIT
# In a fresh alpine:3.21 aarch64 container (no apk radare2): unpack
# rea-radare2-*.tar.zst and rea-r2ghidra-*.tar.zst at /, then check
#   * radare2 6.x runs from /opt/radare2 via /usr/local/bin with only musl +
#     Alpine runtime libraries (rpath, no LD_LIBRARY_PATH), and is not apk's;
#   * aaa / pdf / the JSON commands r2_ida_mcp.py reads (ij, aflj, izj, iSSj,
#     afij, pdfj, axffj) and the r2pipe-style `-q0` protocol it speaks;
#   * `pdg` (Ghidra decompiler) produces C for a gcc-built aarch64 ELF and for
#     clang-built x86-64, x86 (i386) and ARM Thumb-2 objects.
# Writes $OUT/radare2-test.txt and $OUT/hello-aarch64 (the ELF used, for the
# ish guest test).
# usage: test-radare2.sh <rea-radare2-...tar.zst> <rea-r2ghidra-...tar.zst>
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
. "$HERE/UPSTREAM"
R2TAR=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
R2GTAR=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
OUT=${OUT:-$(dirname "$R2TAR")}
mkdir -p "$OUT"
LOG=$OUT/radare2-test.txt
: > "$LOG"
say() { echo "$*" | tee -a "$LOG"; }
fail() { say "FAIL: $*"; exit 1; }

# runtime deps as install.sh installs them, plus compilers for the test inputs
apk add --no-cache libstdc++ zstd tar file python3 gcc musl-dev clang >/dev/null
apk info -e radare2 >/dev/null 2>&1 && fail "apk radare2 must not be installed for this test"
zstd -dc "$R2TAR" | tar -C / -xf -
zstd -dc "$R2GTAR" | tar -C / -xf -
hash -r 2>/dev/null || true

say "== radare2"
[ "$(command -v r2)" = /usr/local/bin/r2 ] || fail "r2 on PATH is $(command -v r2), expected /usr/local/bin/r2"
[ "$(readlink /usr/local/bin/radare2)" = "$R2_PREFIX/bin/radare2" ] || fail "/usr/local/bin/radare2 does not point into $R2_PREFIX"
r2 -v | tee -a "$LOG"
[ "$(r2 -H R2_VERSION)" = "$R2_TAG" ] || fail "radare2 is $(r2 -H R2_VERSION), expected $R2_TAG"
[ "$(r2 -H R2_LIBR_PLUGINS)" = "$R2_PREFIX/lib/radare2/$R2_TAG" ] || fail "R2_LIBR_PLUGINS is $(r2 -H R2_LIBR_PLUGINS)"
for v in R2_PREFIX R2_LIBR_PLUGINS R2_USER_PLUGINS; do say "$v=$(r2 -H $v)"; done
say "NEEDED (radare2 + libr): $(for f in "$R2_PREFIX"/bin/radare2 "$R2_PREFIX"/lib/libr_*.so; do readelf -d "$(readlink -f "$f")" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'; done | sort -u | grep -v '^libr_' | tr '\n' ' ')"
say "RUNPATH: $(readelf -d "$(readlink -f "$R2_PREFIX/bin/radare2")" | sed -n 's/.*\(R.*PATH\).*\[\(.*\)\]/\1=\2/p')"
for b in rabin2 rasm2 rax2 rahash2 radiff2 rafind2; do
  command -v $b >/dev/null || fail "$b missing"
done
[ "$(rasm2 -a arm -b 64 'mov x0, 1')" = 200080d2 ] || fail "rasm2 arm64"
say "rasm2/rax2: $(rax2 0x10) ok"
say "radare2 tarball: $(du -sh "$R2_PREFIX" | cut -f1) installed"

T=$(mktemp -d)
cat > "$T/t.c" <<'C'
#include <stdio.h>
#include <string.h>
int helper(int x) { return x * 3 + 1; }
int check(const char *s) { return strcmp(s, "rea-ish-secret") == 0; }
int sum(const int *a, int n) { int s = 0; for (int i = 0; i < n; i++) if (a[i] > 0) s += a[i]; return s; }
int main(int c, char **v) {
  printf("Hello from REA ish %d\n", helper(c));
  if (c > 1 && check(v[1])) puts("access granted");
  return 0;
}
C
gcc -O0 -g -o "$T/aarch64" "$T/t.c"
cp "$T/aarch64" "$OUT/hello-aarch64"

say "== aaa + pdf main (aarch64 ELF)"
out=$(r2 -q -e scr.color=0 -c 'aaa; pdf @ main' "$T/aarch64" 2>"$T/err") || fail "r2 aaa/pdf exited non-zero: $(cat "$T/err")"
printf '%s\n' "$out" | head -30 | tee -a "$LOG"
printf '%s' "$out" | grep -Eq 'bl (sym|dbg)\.helper' || fail "pdf main does not show the call to helper"

say "== JSON shapes r2_ida_mcp.py reads"
python3 - "$T/aarch64" <<'PY' 2>&1 | tee -a "$LOG"
import json, subprocess, sys
p = subprocess.Popen(["r2", "-q0", "-2", "-e", "scr.color=0", "-e", "scr.interactive=false",
                      "-e", "bin.relocs.apply=true", "-e", "scr.utf8=false", sys.argv[1]],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE)
def rd():
    out = bytearray()
    while True:
        c = p.stdout.read1(65536)
        if not c: raise SystemExit("FAIL: radare2 exited")
        i = c.find(b"\0")
        if i >= 0: out += c[:i]; return out.decode()
        out += c
def cmd(c):
    p.stdin.write((c + "\n").encode()); p.stdin.flush(); return rd()
def j(c):
    t = cmd(c).strip(); s = min([i for i in (t.find("["), t.find("{")) if i >= 0])
    return json.loads(t[s:])
rd()
cmd("aaa")
ij = j("ij"); assert "baddr" in ij["bin"] and ij["bin"]["arch"] == "arm", ij["bin"]
afl = j("aflj"); f = {x["name"]: x for x in afl}
main = f.get("main") or f.get("sym.main") or f.get("dbg.main")
assert main and ("addr" in main or "offset" in main) and "size" in main, list(f)[:20]
addr = main.get("addr", main.get("offset"))
print("aflj keys:", sorted(main)[:12])
iz = j("izj"); assert any("Hello from REA" in s.get("string", "") and "vaddr" in s for s in iz), iz[:3]
seg = j("iSSj"); print("iSSj keys:", sorted(seg[0]) if seg else seg)
assert any(int(s.get("vsize", 0) or 0) > 0 and "vaddr" in s for s in seg) or any(int(s.get("vsize", 0) or 0) > 0 for s in j("iSj"))
afi = j("afij @ %d" % addr); assert isinstance(afi, list) and afi and ("addr" in afi[0] or "offset" in afi[0]), afi
pdf = j("pdfj @ %d" % addr); ops = pdf["ops"]
assert ops and ("addr" in ops[0] or "offset" in ops[0]) and ("disasm" in ops[0] or "opcode" in ops[0]), ops[0]
print("pdfj op keys:", sorted(ops[0])[:14])
refs = j("axffj @ %d" % addr); calls = [r for r in refs if r.get("type") == "CALL" and "ref" in r]
print("axffj:", refs[:3]); assert calls, refs
axt = j("axtj @ %d" % f.get("sym.helper", f.get("dbg.helper"))["addr"]); print("axtj:", axt[:2]); assert axt
v = cmd("?vi sym.check").strip(); assert v.isdigit() and int(v) != 0, v
p.stdin.write(b"q!!\n"); p.stdin.flush(); p.wait(timeout=10)
print("JSON SHAPES OK")
PY
grep -q '^JSON SHAPES OK$' "$LOG" || fail "radare2 JSON shapes changed (see above)"

say "== r2ghidra"
r2 -q -c 'Lc' malloc://16 | tee -a "$LOG"
r2 -q -c 'Lc' malloc://16 | grep -qi ghidra || fail "radare2 does not list the r2ghidra core plugin"
say "sleigh languages: $(r2 -q -c 'pdgs' malloc://16 | wc -l)"
r2 -q -c 'pdgs' malloc://16 | tr '\n' ' ' | tee -a "$LOG"; echo | tee -a "$LOG"

# a header-free variant for the cross targets (no libc headers for them)
sed '/#include/d' "$T/t.c" > "$T/x.c"
sed -i '1i int printf(const char *, ...); int strcmp(const char *, const char *); int puts(const char *);' "$T/x.c"
clang --target=x86_64-linux-gnu -O1 -c -o "$T/x86_64.o" "$T/x.c"
clang --target=i386-linux-gnu -O1 -c -o "$T/i386.o" "$T/x.c"
clang --target=thumbv7-linux-gnueabihf -O1 -c -o "$T/thumb.o" "$T/x.c"

# pdg <file> <function>: expect C-like output from the Ghidra decompiler
pdg() {
  bin=$1; fn=$2
  say "== $(file -b "$bin" | cut -d, -f1-2)  ($(basename "$bin"): $fn)"
  out=$(r2 -q -e scr.color=0 -e bin.relocs.apply=true -c "aaa; s $fn; pdg" "$bin" 2>"$T/err") || true
  printf '%s\n' "$out" | head -40 | tee -a "$LOG"
  grep -Ev '^(WARN|INFO)' "$T/err" | head -5 | tee -a "$LOG"
  printf '%s' "$out" | grep -q 'Ghidra Decompiler Error' && fail "pdg error on $bin $fn"
  printf '%s' "$out" | grep -q '{' && printf '%s' "$out" | grep -q '}' && printf '%s' "$out" | grep -Eq 'return|if *\(' \
    || fail "pdg produced no C on $bin $fn"
}
pdg "$T/aarch64" main
pdg "$T/aarch64" sym.check
pdg "$T/aarch64" sym.sum
pdg "$T/x86_64.o" sym.main
pdg "$T/x86_64.o" sym.sum
pdg "$T/i386.o" sym.sum
pdg "$T/thumb.o" sym.sum

# CVE-2026-145173 (radareorg/radare2#27494, fixed by e7cd9b8 =
# rea/patches/radare2/0001): opening a crafted RPRJ project whose MAPS entry
# is r2pipe://<cmd> ran <cmd> through system(3). The upstream PoC with the
# command replaced by `touch /tmp/r2-pwn1` (same length) must not create the
# file and must log the skipped map.
say "== CVE-2026-145173: RPRJ r2pipe:// map URI is not executed"
python3 -c "import sys; open(sys.argv[1], 'wb').write(bytes.fromhex('5250524a060000002a00000007000000007232706970653a2f2f746f756368202f746d702f72322d70776e31006e616d650034000000000000001d00000001000000000000000000000001000000000000000000000000000000010000000000000000000000'))" "$T/poc.rprj"
cp "$T/poc.rprj" "$OUT/poc-r2pipe.rprj"
rm -f /tmp/r2-pwn1
timeout 30 r2 -N -q "$T/poc.rprj" < /dev/null > "$T/poc.out" 2> "$T/poc.err" || true
sleep 1
cat "$T/poc.err" | tee -a "$LOG"
[ ! -e /tmp/r2-pwn1 ] || fail "CVE-2026-145173: the r2pipe:// map in the RPRJ ran its command"
grep -q 'disallowed URI handler' "$T/poc.err" || fail "CVE-2026-145173: no 'disallowed URI handler' warning (patch not applied?)"
say "OK RPRJ r2pipe:// map skipped, command not run"
grep -q '0001-CVE-2026-145173' /usr/share/doc/rea-radare2/BUILD-INFO.json || fail "BUILD-INFO.json does not list the CVE-2026-145173 patch"
say "BUILD-INFO patches: $(sed -n 's/.*"patches": \(\[[^]]*\]\).*/\1/p' /usr/share/doc/rea-radare2/BUILD-INFO.json)"
say "ALL RADARE2 CHECKS PASSED"
