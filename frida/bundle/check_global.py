#!/usr/bin/python3 -I
"""Frida 全局安装本地自检（不连接设备、不 attach、不注入）。

用法：/usr/bin/python3 -I -B check_global.py
"""
import json
import os
import shutil
import subprocess
import sys
import sysconfig
import tempfile
from importlib.metadata import version
from pathlib import Path

HERE = Path(__file__).resolve().parent
EXPECTED_FRIDA = "@FRIDA_VERSION@"
EXPECTED_TOOLS = "@TOOLS_VERSION@"
manifest_path = HERE / "manifest.json"
if manifest_path.exists():
    m = json.loads(manifest_path.read_text())
    EXPECTED_FRIDA = m.get("frida_core", EXPECTED_FRIDA)
    EXPECTED_TOOLS = m.get("frida_tools", EXPECTED_TOOLS)

PY = "/usr/bin/python3"
BIN = sysconfig.get_path("scripts")
PLATLIB = sysconfig.get_path("platlib")


def fail(msg):
    print("自检失败：" + msg, file=sys.stderr)
    sys.exit(1)


def run(cmd, env):
    r = subprocess.run(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                       text=True, timeout=120)
    if r.returncode != 0:
        print(r.stdout, file=sys.stderr)
        fail("命令失败（%d）：%s" % (r.returncode, " ".join(cmd)))
    return r.stdout.strip()


def main():
    if sys.prefix != sys.base_prefix:
        fail("当前在虚拟环境中运行，请用 /usr/bin/python3 -I -B 执行")
    if BIN != "/usr/bin" or PLATLIB != "/usr/lib/python3.12/site-packages":
        fail("系统路径不匹配：%s / %s" % (BIN, PLATLIB))

    fv = version("frida")
    tv = version("frida-tools")
    print("frida:", fv)
    print("frida-tools:", tv)
    if fv != EXPECTED_FRIDA:
        fail("frida 版本应为 %s" % EXPECTED_FRIDA)
    if tv != EXPECTED_TOOLS:
        fail("frida-tools 版本应为 %s" % EXPECTED_TOOLS)

    tmp_root = tempfile.mkdtemp(prefix="frida-selfcheck-")
    try:
        env = {
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": tmp_root,
            "TMPDIR": tmp_root,
            "LANG": os.environ.get("LANG", "C.UTF-8"),
            "TERM": "dumb",
        }
        print(run([PY, "-I", "-B", "-m", "pip", "--isolated", "check"], env))

        out = run([PY, "-I", "-B", "-c",
                   "import frida\ntry:\n    from frida import _frida\nexcept ImportError:\n    import _frida\nprint(frida.__version__); print(frida.__file__); print(_frida.__file__)"],
                  env).splitlines()
        if out[0] != EXPECTED_FRIDA:
            fail("frida.__version__ = %s" % out[0])
        module_path = out[1]
        print("原生扩展:", out[2])

        for name in ("frida", "frida-ps"):
            exe = os.path.join(BIN, name)
            if not os.path.isfile(exe):
                fail("缺少 " + exe)
            with open(exe, "r", encoding="utf-8", errors="replace") as f:
                shebang = f.readline().strip()
            if not shebang.startswith("#!/usr/bin/python3"):
                fail("%s 的解释器不是系统 Python：%s" % (exe, shebang))
            v = run([exe, "--version"], env)
            print("%s: %s" % (exe, v))
            if v != EXPECTED_FRIDA:
                fail("%s --version 不是 %s" % (exe, EXPECTED_FRIDA))
        run([os.path.join(BIN, "frida"), "--help"], env)
        run([os.path.join(BIN, "frida-ps"), "--help"], env)
    finally:
        shutil.rmtree(tmp_root, ignore_errors=True)

    if module_path != os.path.join(PLATLIB, "frida", "__init__.py"):
        fail("frida 模块不在系统目录：%s" % module_path)

    print("全局安装验证通过。")
    print("虚拟环境:", sys.prefix != sys.base_prefix)
    print("Python 模块:", module_path)
    print("命令目录:", BIN)


if __name__ == "__main__":
    main()
