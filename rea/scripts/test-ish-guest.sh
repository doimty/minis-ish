#!/bin/bash
# SPDX-License-Identifier: MIT
# Run radare2 6.x (+ r2ghidra) inside a real ish guest: the CLI ish that
# aojit/scripts/build_recorder.sh builds (OpenMinis/ish-arm64 at the commit in
# aojit/images.json plus Minis Root's patch series, -Djit=true, i.e. the kernel
# and JIT the Minis app ships) on the app's own rootfs from
# aojit/scripts/prepare_rootfs.sh (Alpine 3.21 minirootfs + Minis config).
# Nothing is recorded (no ISH_JIT_RECORD). macOS arm64 host (CI: macos-26).
#
# usage: test-ish-guest.sh <recorder dir> <rea-radare2.tar.zst> <rea-r2ghidra.tar.zst> <hello-aarch64> [rea-ish bundle]
#   <recorder dir>  has ish, rootfs/alpine-rootfs
#   rea-ish bundle  optional: also install REA itself (install.sh --bundle) in
#                   the guest and decompile through `rea-ish decompile`
#   OUT=<dir>       logs (default ./out/ish-guest)
# Prints ALL ISH GUEST R2 CHECKS PASSED (and ISH GUEST REA CHECK PASSED).
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
REC="$(cd "$1" && pwd)"; R2TAR=$2; R2GTAR=$3; HELLO=$4; BUNDLE=${5:-}
OUT="$(mkdir -p "${OUT:-out/ish-guest}" && cd "${OUT:-out/ish-guest}" && pwd)"
WORK=$(mktemp -d)
I="$REC/ish"; ROOT="$WORK/rootfs"
die() { echo "FAIL: $*"; exit 1; }
# guest command; drop ish's NETDIAG noise
g() { "$I" -f "$ROOT" /bin/sh -c "$1" 2>&1 | { grep -v '^NETDIAG' || true; }; }
# host-side time limit (macOS has no timeout(1))
with_limit() {
  local limit=$1; shift
  "$@" & local pid=$!
  ( sleep "$limit"; echo "FAIL timeout: guest run exceeded ${limit}s"; pkill -9 -P $pid 2>/dev/null; kill -9 $pid 2>/dev/null ) & local w=$!
  wait $pid; local rc=$?
  kill $w 2>/dev/null; wait $w 2>/dev/null
  return $rc
}

echo "== ish $(head -1 "$REC/ish.commit") (patches $(sed -n 2p "$REC/ish.commit")), rootfs $(cat "$REC/rootfs/alpine-rootfs.source")"
rm -rf "$ROOT"; cp -R "$REC/rootfs/alpine-rootfs" "$ROOT"
g 'cat /etc/alpine-release; uname -a; grep -o "abi [0-9a-f]*" /proc/ish/jit' | tee "$OUT/guest.txt"
g "printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > /etc/resolv.conf"

echo "== apk add runtime deps (as install.sh: libstdc++ zstd tar; python3 for the r2_ida_mcp test)"
ok=
for try in 1 2 3; do
  g 'apk update >/tmp/u.log 2>&1; apk add --no-progress libstdc++ zstd tar python3 file >/tmp/a.log 2>&1; echo apk-rc=$?; tail -3 /tmp/a.log' | tee "$WORK/apk.out"
  grep -q 'apk-rc=0' "$WORK/apk.out" && { ok=1; break; }
  sleep 20
done
[ -n "$ok" ] || die "apk add failed in the guest"

echo "== stage files -> /tmp/rt"
S="$WORK/stage"; mkdir -p "$S"
cp "$R2TAR" "$S/radare2.tar.zst"; cp "$R2GTAR" "$S/r2ghidra.tar.zst"; cp "$HELLO" "$S/hello"
cp "$HERE/overlay/ish/r2-ida-mcp/r2_ida_mcp.py" "$HERE/overlay/ish/tests/r2-decompiler.test.py" "$S/"
if [ -n "$BUNDLE" ]; then
  mkdir -p "$S/rel"
  cp "$BUNDLE" "$R2TAR" "$R2GTAR" "$HERE/scripts/install.sh" "$S/rel/"
fi
( cd "$S" && COPYFILE_DISABLE=1 tar cf "$WORK/stage.tar" . )
"$I" -f "$ROOT" /bin/sh -c 'rm -rf /tmp/rt; mkdir -p /tmp/rt && tar xf - -C /tmp/rt && ls /tmp/rt' < "$WORK/stage.tar" 2>&1 | grep -v '^NETDIAG'

cat > "$WORK/r2.sh" <<'SH'
set -u
cd /tmp/rt
zstd -dc radare2.tar.zst | tar -C / -xf - || echo "FAIL: extract radare2"
zstd -dc r2ghidra.tar.zst | tar -C / -xf - || echo "FAIL: extract r2ghidra"
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
chmod +x hello
echo "== hello runs: $(./hello)"
echo "== r2 -v"; r2 -v || echo "FAIL: r2 -v"
echo "R2_LIBR_PLUGINS=$(r2 -H R2_LIBR_PLUGINS)"
echo "== open ELF: iI"; r2 -q -e scr.color=0 -c 'iI~arch,bits,os' hello || echo "FAIL: r2 open"
t0=$(date +%s)
echo "== aaa; afl; pdf @ main"
r2 -q -e scr.color=0 -c 'aaa; afl; pdf @ main' hello > /tmp/pdf.txt 2>/tmp/pdf.err; rc=$?
cat /tmp/pdf.txt | head -40; grep -Ev '^(WARN|INFO)' /tmp/pdf.err | head -5
echo "aaa+pdf: rc=$rc, $(( $(date +%s) - t0 ))s"
[ $rc = 0 ] && grep -Eq "bl (sym|dbg)\.helper" /tmp/pdf.txt && echo "OK pdf" || echo "FAIL: aaa/pdf"
echo "== Lc"; r2 -q -c Lc malloc://16; r2 -q -c Lc malloc://16 | grep -qi ghidra && echo "OK r2ghidra listed" || echo "FAIL: r2ghidra not listed"
t0=$(date +%s)
echo "== pdg sym.check"
r2 -q -e scr.color=0 -c 'aaa; s sym.check; pdg' hello > /tmp/pdg.txt 2>/tmp/pdg.err; rc=$?
cat /tmp/pdg.txt | head -30; grep -Ev '^(WARN|INFO)' /tmp/pdg.err | head -5
echo "pdg: rc=$rc, $(( $(date +%s) - t0 ))s"
grep -q 'Ghidra Decompiler Error' /tmp/pdg.txt && echo "FAIL: pdg error"
grep -q '{' /tmp/pdg.txt && grep -q strcmp /tmp/pdg.txt && echo "OK pdg" || echo "FAIL: pdg produced no C"
t0=$(date +%s)
echo "== pdg main"
r2 -q -e scr.color=0 -c 'aaa; s main; pdg' hello 2>/dev/null | head -30 | tee /tmp/pdgm.txt
grep -q 'helper' /tmp/pdgm.txt && echo "OK pdg main ($(( $(date +%s) - t0 ))s)" || echo "FAIL: pdg main"
for m in pdg fallback pdc; do
  t0=$(date +%s)
  echo "== r2_ida_mcp.py decompile ($m)"
  python3 r2-decompiler.test.py /tmp/rt/r2_ida_mcp.py /tmp/rt/hello check $m > /tmp/mcp-$m.txt 2>&1; rc=$?
  head -25 /tmp/mcp-$m.txt
  [ $rc = 0 ] && echo "OK r2_ida_mcp $m ($(( $(date +%s) - t0 ))s)" || echo "FAIL: r2_ida_mcp $m (rc $rc)"
done
# CVE-2026-145173: a crafted RPRJ whose map URI is r2pipe://touch /tmp/r2-pwn1
echo "== CVE-2026-145173 RPRJ r2pipe:// map"
python3 -c "import sys; open(sys.argv[1], 'wb').write(bytes.fromhex('5250524a060000002a00000007000000007232706970653a2f2f746f756368202f746d702f72322d70776e31006e616d650034000000000000001d00000001000000000000000000000001000000000000000000000000000000010000000000000000000000'))" /tmp/rt/poc.rprj
rm -f /tmp/r2-pwn1
r2 -N -q /tmp/rt/poc.rprj < /dev/null > /tmp/poc.out 2> /tmp/poc.err
sleep 1; cat /tmp/poc.err
# r2 resets the terminal mouse mode on exit without a newline: start a fresh line
echo
if [ -e /tmp/r2-pwn1 ]; then echo "FAIL: CVE-2026-145173 r2pipe map ran its command"
elif grep -q 'disallowed URI handler' /tmp/poc.err; then echo "OK rprj r2pipe blocked"
else echo "FAIL: CVE-2026-145173 no disallowed URI warning"; fi
echo "R2-GUEST-DONE"
SH
echo "== radare2 smoke in the guest"
s=$(date +%s)
run_r2() { "$I" -f "$ROOT" /bin/sh -s < "$WORK/r2.sh" 2>&1 | { grep -v '^NETDIAG' || true; }; }
with_limit 2400 run_r2 > "$OUT/r2-guest.log" 2>&1
cat "$OUT/r2-guest.log"
echo "guest r2 run: $(( $(date +%s) - s ))s"
grep -q '^R2-GUEST-DONE$' "$OUT/r2-guest.log" || die "guest run did not finish"
grep -n 'FAIL' "$OUT/r2-guest.log" && die "radare2 check failed in the ish guest"
for k in "OK pdf" "OK r2ghidra listed" "OK pdg" "OK pdg main" "OK r2_ida_mcp pdg" "OK r2_ida_mcp fallback" "OK r2_ida_mcp pdc" "OK rprj r2pipe blocked"; do
  grep -q "^$k" "$OUT/r2-guest.log" || die "missing: $k"
done
echo "ALL ISH GUEST R2 CHECKS PASSED"

[ -n "$BUNDLE" ] || exit 0
cat > "$WORK/rea.sh" <<'SH'
set -u
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root
cd /tmp/rt/rel
apk add --no-cache radare2 >/dev/null 2>&1 && echo "pre-installed apk $(apk info -e -v radare2) to test its replacement"
t0=$(date +%s)
sh install.sh --bundle "$(ls rea-ish-*.tar.zst)" --yes > /tmp/install.log 2>&1; rc=$?
cat /tmp/install.log
echo "install.sh: rc=$rc, $(( $(date +%s) - t0 ))s"
[ $rc = 0 ] || echo "FAIL: install.sh"
apk info -e radare2 >/dev/null 2>&1 && echo "FAIL: apk radare2 still installed"
echo "r2 on PATH: $(command -v r2) -> $(r2 -v | head -1)"
rea-ish --ish-env | grep -E '^(R2IDA_R2|R2IDA_DECOMPILER|REA_RIZIN_COMMAND|SLEIGHHOME)='
t0=$(date +%s)
rea-ish decompile /tmp/rt/hello check --json > /tmp/dec.json 2>/tmp/dec.err; rc=$?
head -c 1500 /tmp/dec.json; echo; tail -5 /tmp/dec.err
echo "rea-ish decompile: rc=$rc, $(( $(date +%s) - t0 ))s"
[ $rc = 0 ] && grep -q strcmp /tmp/dec.json && echo "OK rea-ish decompile" || echo "FAIL: rea-ish decompile"
echo "REA-GUEST-DONE"
SH
echo "== REA install.sh + rea-ish decompile in the guest"
s=$(date +%s)
run_rea() { "$I" -f "$ROOT" /bin/sh -s < "$WORK/rea.sh" 2>&1 | { grep -v '^NETDIAG' || true; }; }
with_limit 3600 run_rea > "$OUT/rea-guest.log" 2>&1
cat "$OUT/rea-guest.log"
echo "guest REA run: $(( $(date +%s) - s ))s"
grep -q '^REA-GUEST-DONE$' "$OUT/rea-guest.log" || die "guest REA run did not finish"
grep -n 'FAIL' "$OUT/rea-guest.log" && die "REA check failed in the ish guest"
grep -q '^OK rea-ish decompile' "$OUT/rea-guest.log" || die "missing: OK rea-ish decompile"
echo "ISH GUEST REA CHECK PASSED"
