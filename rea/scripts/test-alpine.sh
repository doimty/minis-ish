#!/bin/sh
# SPDX-License-Identifier: MIT
# Inside Alpine 3.21 aarch64: install the offline bundle like Minis does
# (scripts/install.sh --bundle), then check doctor, MCP startup + tools/list,
# hidden tools, the radare2 engine on a gcc-built ELF, the frida shim
# (offline), and MCP over local HTTP. Writes $OUT/rea-ish-smoke.txt.
# usage: [REA_ISH_INSTALL_ARGS=--with-frida] test-alpine.sh <rea-ish-...tar.zst>
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
BUNDLE=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
OUT=${OUT:-$(dirname "$BUNDLE")}
LOG=$OUT/rea-ish-smoke.txt
: > "$LOG"
say() { echo "$*" | tee -a "$LOG"; }
fail() { say "FAIL: $*"; exit 1; }
# run a test command, append its output to the log, fail on a non-zero exit
check() { name=$1; shift; rc=0; "$@" > "$T/check.out" 2>&1 || rc=$?; cat "$T/check.out" | tee -a "$LOG"; [ "$rc" = 0 ] || fail "$name (exit $rc)"; }

# REA_ISH_INSTALL_ARGS: extra install.sh options, e.g. --with-frida
sh "$HERE/scripts/install.sh" --bundle "$BUNDLE" --yes ${REA_ISH_INSTALL_ARGS:-}
command -v rea-ish >/dev/null || fail "rea-ish not on PATH"
PKG=/opt/rea-ish/lib/node_modules/rea-agents
T=$(mktemp -d)

. "$HERE/UPSTREAM"
say "== versions"
say "$(rea-ish --version 2>&1 | head -1) / $(node -v) / $(radare2 -v | head -1)"
rea-ish --ish-env | tee -a "$LOG"

say "== radare2 $R2_TAG from install.sh ($R2_PREFIX)"
[ "$(radare2 -H R2_VERSION)" = "$R2_TAG" ] || fail "radare2 on PATH is $(radare2 -H R2_VERSION 2>&1), expected $R2_TAG"
[ "$(readlink -f "$(command -v radare2)")" = "$(readlink -f "$R2_PREFIX/bin/radare2")" ] || fail "radare2 on PATH is $(command -v radare2), not $R2_PREFIX"
rea-ish --ish-env | grep -qx "R2IDA_R2=$R2_PREFIX/bin/radare2" || fail "rea-ish does not point R2IDA_R2 at $R2_PREFIX"
rea-ish --ish-env | grep -qx "REA_RIZIN_COMMAND=$R2_PREFIX/bin/radare2" || fail "rea-ish does not point REA_RIZIN_COMMAND at $R2_PREFIX"
if [ "${REA_ISH_EXPECT_APK_R2_REMOVED:-}" = 1 ]; then
  apk info -e radare2 >/dev/null 2>&1 && fail "install.sh left apk radare2 installed"
  [ ! -e /usr/bin/radare2 ] || fail "/usr/bin/radare2 still there"
  say "apk radare2 5.9.8 replaced: ok"
fi

say "== doctor (rea-ish doctor --json)"
rea-ish doctor --json > "$T/doctor.json" || true
jq -c '{healthy, environment_healthy, scope: .scope, scope_checks: [.scope_checks[] | {name, ok}], not_configured_optional_engines: [.informational_checks[] | select(.ok == false) | .name]}' "$T/doctor.json" | tee -a "$LOG"
[ "$(jq -r '.healthy and .environment_healthy and ([.scope_checks[] | .ok] | all)' "$T/doctor.json")" = true ] || fail "doctor is not healthy"

say "== hello ELF (gcc -O0)"
apk add --no-cache gcc musl-dev >/dev/null
cat > "$T/hello.c" <<'C'
#include <stdio.h>
#include <string.h>
int helper(int x) { return x * 3 + 1; }
int check(const char *s) { return strcmp(s, "rea-ish-secret") == 0; }
int main(int c, char **v) {
  printf("Hello from REA ish %d\n", helper(c));
  if (c > 1 && check(v[1])) puts("access granted");
  return 0;
}
C
gcc -O0 -g -o "$T/hello" "$T/hello.c"
file "$T/hello" | tee -a "$LOG"

say "== pseudocode engine (r2ghidra pdg / pdc fallback)"
# install.sh installs r2ghidra from a tarball next to the bundle (CI puts it there)
expect_r2g=${REA_ISH_EXPECT_R2GHIDRA:-}
if [ -z "$expect_r2g" ]; then
  if ls "$(dirname "$BUNDLE")"/rea-r2ghidra-*-alpine3.21-aarch64.tar.zst >/dev/null 2>&1; then expect_r2g=1; else expect_r2g=0; fi
fi
R2SRV=$PKG/ish/r2-ida-mcp/r2_ida_mcp.py
if [ "$expect_r2g" = 1 ]; then
  rea-ish --ish-env | grep -qx 'R2IDA_DECOMPILER=pdg' || fail "rea-ish does not default to pdg with r2ghidra installed"
  rea-ish doctor --json 2>&1 >/dev/null | grep 'pseudocode:' | tee -a "$LOG" | grep -q 'R2IDA_DECOMPILER=pdg' || fail "doctor does not report pdg"
  check "r2 decompile pdg" python3 "$PKG/ish/tests/r2-decompiler.test.py" "$R2SRV" "$T/hello" check pdg
  check "r2 decompile pdg->pdc fallback" python3 "$PKG/ish/tests/r2-decompiler.test.py" "$R2SRV" "$T/hello" check fallback
else
  rea-ish --ish-env | grep -qx 'R2IDA_DECOMPILER=pdc' || fail "rea-ish does not default to pdc without r2ghidra"
fi
check "r2 decompile pdc" python3 "$PKG/ish/tests/r2-decompiler.test.py" "$R2SRV" "$T/hello" check pdc

say "== MCP stdio: tools/list + radare2 core tools"
node "$PKG/ish/tests/mcp-smoke.mjs" --cmd "rea-ish mcp" --binary "$T/hello" --json "$T/smoke.json" 2>&1 | grep -v '^{"level"' | tee -a "$LOG"
[ "$(jq -r '[.results[] | select(.ok == false and (.optional | not))] | length' "$T/smoke.json")" = 0 ] || fail "core smoke failed"
listed=$(jq -r '.tools | length' "$T/smoke.json")
say "advertised tools: $listed"
leaked=$(jq -r --arg h "$(rea-ish --ish-env | sed -n 's/^REA_MCP_HIDDEN_TOOLS=\([^ ]*\).*/\1/p')" '($h | split(",")) as $hidden | [.tools[] | select(. as $t | $hidden | index($t))] | join(",")' "$T/smoke.json")
[ -z "$leaked" ] || fail "hidden tools advertised: $leaked"
say "hidden tools absent from tools/list: ok"
if ! python3 -P -c 'import importlib.util,sys; s=importlib.util.find_spec("frida"); sys.exit(0 if s and s.origin else 1)' 2>/dev/null; then
  jq -e '.tools | index("list_frida_devices") | not' "$T/smoke.json" >/dev/null || fail "frida tools advertised without the frida Python client"
  say "frida tools hidden (no frida Python client): ok"
fi
jq -r '.tools | join(" ")' "$T/smoke.json" > "$OUT/rea-ish-tools.txt"

say "== CLI one-shot through radare2"
rea-ish decompile "$T/hello" check --json | jq -r '.normalized_result // .result | tostring' | head -c 600 | tee -a "$LOG"; echo | tee -a "$LOG"
rea-ish function "$T/hello" main --json | jq -c '{provider, upstream: .raw_result.upstream, callees: .normalized_result.callees}' | head -c 800 | tee -a "$LOG"; echo | tee -a "$LOG"

say "== frida shim (offline, fake frida 17.32.1 API)"
check "frida shim (fake)" node "$PKG/ish/tests/frida-shim.test.mjs" "$PKG/node_modules/frida"
if python3 -P -c 'import importlib.util,sys; s=importlib.util.find_spec("frida"); sys.exit(0 if s and s.origin else 1)' 2>/dev/null; then
  check "frida shim (real)" env REA_FRIDA_TEST_REAL=1 node "$PKG/ish/tests/frida-shim.test.mjs" "$PKG/node_modules/frida"
else
  say "real frida python module not installed: real import test skipped"
fi
say "== frida through REA MCP (fake frida, remote 127.0.0.1:27042)"
check "frida MCP (fake)" env PYTHONPATH="$PKG/ish/tests/fake_frida" REA_FRIDA_REMOTE=127.0.0.1:27042 REA_MCP_HIDDEN_TOOLS="$(sed -n '/^[^#]/p' "$PKG/ish/hidden-tools.txt" | tr -s ' \n' ',,' | sed 's/^,//;s/,$//')" \
  node "$PKG/ish/tests/frida-mcp.test.mjs" "rea-ish mcp"

say "== MCP over local HTTP"
rea-ish mcp --http --port 18765 2> "$T/http.log" &
pid=$!
ok=
for i in $(seq 1 60); do
  if grep -q 'MCP transport listening' "$T/http.log" 2>/dev/null; then ok=1; break; fi
  sleep 1
done
[ -n "$ok" ] || { cat "$T/http.log"; fail "HTTP listener did not start"; }
url=$(grep -o '"url":"[^"]*"' "$T/http.log" | head -1 | cut -d'"' -f4)
say "listening: $url"
check "MCP over HTTP" node "$PKG/ish/tests/mcp-http.test.mjs" "$url"
kill "$pid" 2>/dev/null || true
wait "$pid" 2>/dev/null || true
say "ALL REA-ISH CHECKS PASSED"
