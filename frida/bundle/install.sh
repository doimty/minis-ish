#!/bin/sh
# Frida @FRIDA_VERSION@ / frida-tools @TOOLS_VERSION@ 全局离线安装器
# 目标：Minis Root 内的 Alpine 3.21 aarch64（musl）系统 Python /usr/bin/python3（CPython 3.12）
# 用法：在解压后的包目录外或内均可执行：sh /path/to/install.sh
# 可选：FRIDA_DEPLOY_SKIP_APK=1 跳过缺 pip 时的 APK 补装。
set -eu

FRIDA_VERSION='@FRIDA_VERSION@'
TOOLS_VERSION='@TOOLS_VERSION@'
PY=/usr/bin/python3

step='检查执行环境'
fail() {
    printf '停止：%s\n' "$1" >&2
    exit 1
}
on_exit() {
    st=$1
    if [ "$st" -ne 0 ]; then
        printf '安装失败，阶段：%s；退出码：%s\n' "$step" "$st" >&2
    fi
}
trap 'on_exit $?' 0
trap 'exit 130' INT
trap 'exit 143' TERM

bundle_dir=$(cd "$(dirname "$0")" && pwd -P)

[ "$(uname -s)" = Linux ] || fail '需要 Minis 内的 Linux 终端'
[ "$(uname -m)" = aarch64 ] || fail '需要 aarch64 架构'
[ "$(id -u)" = 0 ] || fail '需要 Minis 内的 root 用户'
for t in uname id cat grep awk sha256sum ldd; do
    command -v "$t" >/dev/null 2>&1 || fail "缺少基础命令：$t"
done
case "$(cat /etc/alpine-release 2>/dev/null)" in
    3.21.*) ;;
    *) fail '需要 Alpine 3.21；不自动切换系统分支' ;;
esac
ldd --version 2>&1 | grep -qi musl || fail '需要 musl 运行库'
[ -x "$PY" ] || fail "缺少 $PY"

step='检查系统 Python'
"$PY" -I -B - <<'PYCHECK'
import platform, sys, sysconfig
assert sys.platform == 'linux' and platform.machine() == 'aarch64', 'Python 运行环境不匹配'
assert sys.implementation.name == 'cpython', '需要 CPython'
assert sys.version_info[:2] == (3, 12), '需要 CPython 3.12'
assert sys.prefix == sys.base_prefix == '/usr', '需要 /usr 下的系统 Python（不能在虚拟环境中运行）'
assert sysconfig.get_path('scripts') == '/usr/bin', '系统命令目录不匹配'
assert sysconfig.get_path('platlib') == '/usr/lib/python3.12/site-packages', '系统模块目录不匹配'
print('系统 Python:', sys.version.split()[0])
PYCHECK

step='确认系统 pip'
if ! "$PY" -I -B -c 'import pip' >/dev/null 2>&1; then
    case "${FRIDA_DEPLOY_SKIP_APK:-0}" in
        0)
            command -v apk >/dev/null 2>&1 || fail '缺少 pip，且没有 apk 可补装'
            apk add --no-cache py3-pip
            ;;
        *) fail '缺少系统 pip（已设置 FRIDA_DEPLOY_SKIP_APK=1，未补装）' ;;
    esac
fi
"$PY" -I -B -m pip --isolated --version

step='校验包内文件'
cd "$bundle_dir"
sha256sum -c SHA256SUMS
[ -f requirements.lock ] || fail '缺少 requirements.lock'
[ -d wheels ] || fail '缺少 wheels/'

step='安装前依赖检查'
"$PY" -I -B -m pip --isolated check

step='离线安装到系统 Python'
"$PY" -I -B -m pip --isolated install \
    --break-system-packages --prefix /usr --root-user-action=ignore \
    --no-index --no-cache-dir --only-binary=:all: \
    --find-links "$bundle_dir/wheels" \
    -r "$bundle_dir/requirements.lock"

step='安装预编译桥'
if [ -f "$bundle_dir/bridges/frida-bridges.js" ]; then
    mkdir -p /usr/share/frida/bridges
    cp "$bundle_dir/bridges/frida-bridges.js" "$bundle_dir/bridges/versions.json" /usr/share/frida/bridges/
    chmod 644 /usr/share/frida/bridges/*
    printf '桥：/usr/share/frida/bridges/frida-bridges.js\n'
fi
[ -f "$bundle_dir/USAGE.md" ] && { mkdir -p /usr/share/doc/frida; cp "$bundle_dir/USAGE.md" /usr/share/doc/frida/USAGE.md; }

step='安装后自检'
"$PY" -I -B "$bundle_dir/check_global.py"

step='完成'
printf 'Frida %s / frida-tools %s 已全局安装到 %s。\n' "$FRIDA_VERSION" "$TOOLS_VERSION" "$PY"
