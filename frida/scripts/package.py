#!/usr/bin/env python3
"""组装 frida-<ver>-ish-musl-aarch64-global.zip 及配套部署说明。

输入：frida-out/（build-in-alpine.sh 的产物：wheels/、build-info.env、frida-ext-needed.txt）
输出：frida-out/dist/ 下的 ZIP、ZIP.sha256、frida-<ver>-minis-global-deploy.md
用法：python3 frida/scripts/package.py <repo_root> <run_id>
"""
import hashlib
import json
import os
import re
import shutil
import sys
import zipfile
from pathlib import Path

root = Path(sys.argv[1]).resolve()
run_id = sys.argv[2] if len(sys.argv) > 2 else "local"
fdir = root / "frida"
out = root / "frida-out"
info = dict(l.split("=", 1) for l in (out / "build-info.env").read_text().splitlines() if "=" in l)
FV, TV = info["FRIDA_VERSION"], info["TOOLS_VERSION"]
name = f"frida-{FV}-ish-musl-aarch64-global"
dist = out / "dist"
stage = dist / name
shutil.rmtree(dist, ignore_errors=True)
(stage / "wheels").mkdir(parents=True)


def sha256(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def norm(n):
    return re.sub(r"[-_.]+", "-", n).lower()


# ---- wheels / lock ----
pkgs = []
for whl in sorted((out / "wheels").glob("*.whl")):
    dist_name, ver = whl.name.split("-")[:2]
    pkgs.append((norm(dist_name), ver, whl.name))
    shutil.copy2(whl, stage / "wheels" / whl.name)
order = {"frida": 0, "frida-tools": 1}
pkgs.sort(key=lambda p: (order.get(p[0], 2), p[0]))
names = [p[0] for p in pkgs]
assert names.count("frida") == 1 and names.count("frida-tools") == 1, names
assert dict((p[0], p[1]) for p in pkgs)["frida"] == FV
assert dict((p[0], p[1]) for p in pkgs)["frida-tools"] == TV
lock = [f"{n}=={v}" for n, v, _ in pkgs]
(stage / "requirements.lock").write_text("\n".join(lock) + "\n")

# ---- scripts ----
for fn in ("install.sh", "check_global.py", "README.md"):
    s = (fdir / "bundle" / fn).read_text()
    s = s.replace("@FRIDA_VERSION@", FV).replace("@TOOLS_VERSION@", TV)
    if fn == "README.md":
        s = s.replace("@WHEEL_LIST@", "\n".join(f"- `{w}`" for _, _, w in pkgs))
    (stage / fn).write_text(s)
os.chmod(stage / "install.sh", 0o755)
os.chmod(stage / "check_global.py", 0o755)

# ---- 17.x 预编译桥 + 切换/调用说明 ----
if (out / "bridges").is_dir():
    shutil.copytree(out / "bridges", stage / "bridges")
usage_src = fdir / "docs" / "usage-17.md"
if usage_src.exists() and int(FV.split(".")[0]) >= 17:
    (stage / "USAGE.md").write_text(usage_src.read_text().replace("@FRIDA_VERSION@", FV).replace("@TOOLS_VERSION@", TV))

# ---- static validation ----
needed_txt = (out / "frida-ext-needed.txt").read_text() if (out / "frida-ext-needed.txt").exists() else ""
needed = re.findall(r"Shared library: \[([^\]]+)\]", needed_txt)
interp = re.findall(r"interpreter: ([^\]]+)\]", needed_txt)
static = {
    "frida_wheel": f"frida-{FV}-cp37-abi3-linux_aarch64.whl",
    "extension": [n for n in zipfile.ZipFile(stage / "wheels" / f"frida-{FV}-cp37-abi3-linux_aarch64.whl").namelist() if n.endswith(".so")],
    "elf_machine": "AArch64",
    "dynamic_needed": needed,
    "program_interpreter": interp[0] if interp else None,
    "glibc_symbols_required": False,
    "py_limited_api": "cp37 (Py_LIMITED_API=0x03070000)",
}
assert not any(n in ("libc.so.6", "libm.so.6", "libpthread.so.0", "libdl.so.2") or n.startswith("ld-linux") for n in needed), needed
(stage / "static-validation.json").write_text(json.dumps(static, ensure_ascii=False, indent=2) + "\n")

upstream = {
    "frida_repo": "https://github.com/frida/frida",
    "frida_tag": FV,
    "frida_commit": info.get("FRIDA_COMMIT"),
    "frida_deps_version": info.get("FRIDA_DEPS_VERSION"),
    "prebuilt_toolchain": f"https://build.frida.re/deps/{info.get('FRIDA_DEPS_VERSION')}/toolchain-linux-arm64-musl.tar.bz2",
    "prebuilt_sdk": f"https://build.frida.re/deps/{info.get('FRIDA_DEPS_VERSION')}/sdk-linux-arm64-musl.tar.bz2",
    "frida_tools_sdist": f"https://pypi.org/project/frida-tools/{TV}/",
    "build_machine": info.get("BUILD_MACHINE"),
    "build_container": "alpine:" + info.get("ALPINE_RELEASE", ""),
    "musl": info.get("MUSL_VERSION"),
    "gcc": info.get("GCC_VERSION"),
    "python": info.get("PYTHON_VERSION"),
    "ci": f"https://github.com/doimty/minis-ish/actions/runs/{run_id}",
}
(stage / "upstream-inputs.json").write_text(json.dumps(upstream, ensure_ascii=False, indent=2) + "\n")

manifest = {
    "name": name,
    "frida_core": FV,
    "frida_tools": TV,
    "target": {"os": "Linux", "arch": "aarch64", "libc": "musl", "alpine": "3.21", "python": "CPython 3.12"},
    "installation": {
        "mode": "global",
        "interpreter": "/usr/bin/python3",
        "prefix": "/usr",
        "creates_virtual_environment": False,
        "offline": True,
    },
    "requirements": lock,
    "artifacts": [w for _, _, w in pkgs],
    "artifact_sha256": {w: sha256(stage / "wheels" / w) for _, _, w in pkgs},
}
(stage / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")

# ---- SHA256SUMS ----
files = sorted(p.relative_to(stage).as_posix() for p in stage.rglob("*") if p.is_file())
(stage / "SHA256SUMS").write_text("".join(f"{sha256(stage / f)}  {f}\n" for f in files))

# ---- ZIP ----
zip_path = dist / f"{name}.zip"
all_files = sorted(p for p in stage.rglob("*") if p.is_file())
with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    z.write(stage, f"{name}/")
    z.write(stage / "wheels", f"{name}/wheels/")
    for p in all_files:
        z.write(p, f"{name}/{p.relative_to(stage).as_posix()}")
zsha = sha256(zip_path)
zsize = zip_path.stat().st_size
(dist / f"{name}.zip.sha256").write_text(f"{zsha}  {name}.zip\n")

# ---- deploy doc ----
zh = {1: "一", 2: "两", 3: "三", 4: "四", 5: "五", 6: "六", 7: "七", 8: "八", 9: "九", 10: "十"}
n = len(pkgs)
table = "\n".join(f"| {nm} | {v} | `{w}` |" for nm, v, w in pkgs)
exp = "    " + ", ".join(repr(l) for l in lock) + ","
doc = (fdir / "docs" / "deploy-template.md").read_text()
rep = {
    "@WHEEL_TABLE@": table,
    "@EXPECTED_SET@": exp,
    "@ZIP_SHA256@": zsha,
    "@ZIP_SIZE@": f"{zsize:,}",
    "@ZIP_MIB@": f"{zsize / 1048576:.2f}",
    "@FILE_COUNT@": str(len(all_files)),
    "@WHEEL_COUNT_ZH@": zh.get(n, str(n)),
    "@WHEEL_COUNT@": str(n),
    "@FRIDA_VERSION@": FV,
    "@TOOLS_VERSION@": TV,
    "@INTERP@": static["program_interpreter"] or "?",
    "@NEEDED@": "、".join(f"`{x}`" for x in needed) or "无",
    "@RUN_ID@": run_id,
    "@MUSL@": (info.get("MUSL_VERSION") or "").replace("musl-", ""),
    "@PYVER@": info.get("PYTHON_VERSION", ""),
    "@FRIDA_COMMIT@": info.get("FRIDA_COMMIT", ""),
    "@DEPS_VERSION@": info.get("FRIDA_DEPS_VERSION", ""),
    "@ALPINE@": info.get("ALPINE_RELEASE", ""),
    "@GCC@": info.get("GCC_VERSION", ""),
}
for k, v in rep.items():
    doc = doc.replace(k, v)
left = re.findall(r"@[A-Z_0-9]+@", doc)
assert not left, left
if (stage / "USAGE.md").exists():
    doc = doc.rstrip("\n") + "\n\n" + (stage / "USAGE.md").read_text()
(dist / f"frida-{FV}-minis-global-deploy.md").write_text(doc)

summary = {"zip": zip_path.name, "zip_size": zsize, "zip_sha256": zsha, "file_count": len(all_files),
           "wheels": [{"name": a, "version": b, "file": c, "size": (stage / "wheels" / c).stat().st_size} for a, b, c in pkgs]}
(dist / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
print(json.dumps(summary, indent=2))
