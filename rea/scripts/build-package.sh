#!/bin/sh
# SPDX-License-Identifier: MIT
# Build the rea-ish npm package from pinned upstream REA source:
#   1. fetch morluto/rea at REA_UPSTREAM_TAG and verify its commit
#   2. apply rea/patches/*.patch, copy rea/overlay/* over the tree
#   3. npm ci (dev toolchain), compile TypeScript, generate skill metadata
#   4. drop bundleDependencies/shrinkwrap and the npm `frida` optional dep
#      (dependencies are resolved for musl inside Alpine by bundle-alpine.sh)
#   5. npm pack -> $OUT/rea-agents-<REA_ISH_VERSION>.tgz
# Needs git, node (the .nvmrc release: 24.x; 22.23+ with TypeScript stripping
# also works), npm. Runs on any Linux; CI uses ubuntu-24.04-arm.
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
. "$HERE/UPSTREAM"
WORK=${WORK:-$HERE/../work/rea}
OUT=${OUT:-$HERE/../out/rea}
SRC=$WORK/src
mkdir -p "$WORK" "$OUT"
rm -rf "$SRC"
git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$REA_UPSTREAM_TAG" "$REA_UPSTREAM_REPO" "$SRC"
got=$(git -C "$SRC" rev-parse HEAD)
if [ "$got" != "$REA_UPSTREAM_COMMIT" ]; then
  echo "upstream tag $REA_UPSTREAM_TAG is $got, expected $REA_UPSTREAM_COMMIT" >&2
  exit 1
fi
for p in "$HERE"/patches/*.patch; do
  echo "applying $(basename "$p")"
  git -C "$SRC" apply --whitespace=nowarn "$p"
done
cp -R "$HERE"/overlay/. "$SRC"/
cp "$HERE/NOTICE" "$SRC/ish/NOTICE"
cp "$HERE/README.md" "$SRC/ish/README.zh-CN.md"
cp "$HERE/UPSTREAM" "$SRC/ish/UPSTREAM"
chmod +x "$SRC/ish/bin/rea-ish" "$SRC/ish/r2-ida-mcp/r2_ida_mcp.py"

cd "$SRC"
npm ci --no-audit --no-fund --ignore-scripts
npm run compile
node scripts/generate-skill-metadata.mjs

node - "$REA_ISH_VERSION" "$REA_UPSTREAM_TAG" "$REA_UPSTREAM_COMMIT" <<'JS'
const fs = require("node:fs");
const [ishVersion, tag, commit] = process.argv.slice(2);
const pkg = JSON.parse(fs.readFileSync("package.json", "utf8"));
// Dependencies are resolved for the target libc at install time.
delete pkg.bundleDependencies;
delete pkg.bundledDependencies;
// REA's Frida tools use the rea-ish shim (ish/frida-shim) backed by the
// frida 17.32.1 Python bindings instead of the npm frida 17 prebuilds.
if (pkg.optionalDependencies) delete pkg.optionalDependencies.frida;
if (pkg.optionalDependencies && Object.keys(pkg.optionalDependencies).length === 0)
  delete pkg.optionalDependencies;
delete pkg.allowScripts;
delete pkg.devDependencies;
delete pkg.overrides;
for (const s of ["prepare", "prepack", "prepublishOnly"]) delete pkg.scripts?.[s];
pkg.files = pkg.files.filter((f) => f !== "npm-shrinkwrap.json");
pkg.files.push("ish");
pkg.bin = { ...pkg.bin, "rea-ish": "ish/bin/rea-ish" };
// The package version stays the upstream 7.0.0 that the compiled catalog and
// skill metadata record; the rea-ish release is identified here.
pkg.reaIsh = {
  version: ishVersion,
  upstream: { repository: "https://github.com/morluto/rea", tag, commit },
  source: "https://github.com/doimty/minis-ish/tree/main/rea",
};
fs.writeFileSync("package.json", JSON.stringify(pkg, null, 2) + "\n");
JS
rm -f npm-shrinkwrap.json
npm pack --ignore-scripts --pack-destination "$OUT" >/dev/null
mv "$OUT/rea-agents-7.0.0.tgz" "$OUT/rea-agents-$REA_ISH_VERSION.tgz"
ls -l "$OUT/rea-agents-$REA_ISH_VERSION.tgz"
