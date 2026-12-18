#!/bin/sh
# 在 alpine:3.21 (linux/arm64) 容器内运行：编译 Frida Python 绑定（musl），
# 打出 frida wheel、frida-tools wheel，下载其余纯 Python 依赖，并在干净 venv 中自检。
# 用法：FRIDA_VERSION=16.1.4 TOOLS_VERSION=12.2.1 sh /w/scripts/build-in-alpine.sh
set -eux
set -o pipefail

FRIDA_VERSION="${FRIDA_VERSION:-16.1.4}"
TOOLS_VERSION="${TOOLS_VERSION:-12.2.1}"
W=/w
OUT="$W/frida-out"
WHEELS="$OUT/wheels"
mkdir -p "$WHEELS" "$OUT/logs"

cat /etc/alpine-release
uname -a

apk add --no-cache \
    build-base linux-headers git bash perl curl coreutils findutils file \
    python3 python3-dev py3-pip py3-setuptools py3-wheel \
    nodejs npm pkgconf binutils xz bzip2 tar unzip zip \
    samurai bison flex

python3 --version
gcc --version | head -1
node --version
npm --version

git config --global advice.detachedHead false
git config --global --add safe.directory '*'

PY=/usr/bin/python3
PYVER=$($PY -c 'import sys; print("%d.%d" % sys.version_info[:2])')

# Frida >= 16.2 换成了 configure + meson 构建，旧 Makefile 目标不存在了。
FRIDA_MAJOR=$(echo "$FRIDA_VERSION" | cut -d. -f1)
FRIDA_MINOR=$(echo "$FRIDA_VERSION" | cut -d. -f2)
if [ "$FRIDA_MAJOR" -gt 16 ] || { [ "$FRIDA_MAJOR" -eq 16 ] && [ "$FRIDA_MINOR" -ge 2 ]; }; then
    NEW_BUILD=1
else
    NEW_BUILD=0
fi

# GCC 14（Alpine 3.21）把若干旧警告升级为错误；降级回警告。
cat > /usr/local/bin/frida-gcc <<'WRAP'
#!/bin/sh
exec /usr/bin/gcc -Wno-error=incompatible-pointer-types -Wno-error=implicit-function-declaration -Wno-error=int-conversion -Wno-error=return-mismatch "$@"
WRAP
chmod +x /usr/local/bin/frida-gcc
export CC=/usr/local/bin/frida-gcc
export CXX=g++

mkdir -p /src && cd /src

if [ "$NEW_BUILD" = 1 ]; then
    # ---- 新构建系统：frida-python 独立仓库自带 meson，按 frida-core.wrap 拉同版本 frida-core ----
    if [ ! -d frida-python ]; then
        git clone --depth 1 --branch "$FRIDA_VERSION" --recurse-submodules --shallow-submodules \
            https://github.com/frida/frida-python.git frida-python
    fi
    # frida-core 17 的 Compiler 后端（esbuild + typescript-go，frida-compile / REPL 编 .ts 用）需要 Go >= 1.26；
    # Alpine 3.21 的 go 太旧，用官方静态 Go 工具链。
    GO_VERSION="${GO_VERSION:-1.27.5}"
    if [ ! -x /usr/local/go/bin/go ]; then
        curl -fsSL --retry 3 "https://go.dev/dl/go$GO_VERSION.linux-arm64.tar.gz" | tar -xz -C /usr/local
    fi
    export PATH="/usr/local/go/bin:$PATH" GOTOOLCHAIN=local GOFLAGS=-modcacherw
    go version
    cd frida-python
    FRIDA_COMMIT=$(git rev-parse HEAD)
    BUILD_MACHINE=linux-arm64-musl
    rm -rf build dist *.egg-info
    ./configure 2>&1 | tee "$OUT/logs/configure.log"
    grep -q "Building without Compiler backend" "$OUT/logs/configure.log" && { echo "Compiler backend missing"; exit 1; }
    make 2>&1 | tee "$OUT/logs/make.log"
    EXT=$(find build/frida -maxdepth 1 -type f -name '_frida.*' ! -name '*.pyi')
    [ "$(echo "$EXT" | wc -l)" = 1 ]
    ls -la "$EXT"
    file "$EXT"
    readelf -d "$EXT" | grep -E 'NEEDED|SONAME' || true
    strip --strip-unneeded "$EXT"
    ls -la "$EXT"
    FRIDA_VERSION="$FRIDA_VERSION" FRIDA_EXTENSION="$PWD/$EXT" \
        $PY -m pip wheel --no-build-isolation --no-deps --no-cache-dir -w "$WHEELS" .
    DEPS_VERSION=$(sed -n '/^version *= */{s/^version *= *"\(.*\)"/\1/p;q;}' releng/deps.toml 2>/dev/null || true)
    cd /src
else
    # ---- 旧构建系统（<= 16.1）----
    if [ ! -d frida ]; then
        git clone --depth 1 --branch "$FRIDA_VERSION" https://github.com/frida/frida.git frida
    fi
    cd frida
    git submodule update --init --depth 1 frida-gum frida-core frida-python frida-tools releng/meson
    FRIDA_COMMIT=$(git rev-parse HEAD)

    BUILD_MACHINE="linux-arm64-$(releng/detect-variant.sh)"
    echo "build machine: $BUILD_MACHINE"
    [ "$BUILD_MACHINE" = linux-arm64-musl ]

    make "build/tmp_thin-$BUILD_MACHINE/frida-python$PYVER/.frida-stamp" \
        PYTHON="$PY" \
        PYTHON_INCDIR="/usr/include/python$PYVER" \
        2>&1 | tee "$OUT/logs/make.log"
    EXT="$PWD/build/frida_thin-$BUILD_MACHINE/lib/python$PYVER/site-packages/_frida.so"
    ls -la "$EXT"
    file "$EXT"
    readelf -d "$EXT" | grep -E 'NEEDED|SONAME' || true

    cd frida-python
    rm -rf build dist *.egg-info
    FRIDA_VERSION="$FRIDA_VERSION" FRIDA_EXTENSION="$EXT" \
        $PY -m pip wheel --no-build-isolation --no-deps --no-cache-dir -w "$WHEELS" .
    cd ..
    DEPS_VERSION=$(sed -n 's/^frida_deps_version = //p' releng/deps.mk)
fi
ls -la "$WHEELS"
FRIDA_WHL="$WHEELS/frida-$FRIDA_VERSION-cp37-abi3-linux_aarch64.whl"
[ -f "$FRIDA_WHL" ]

# ---- frida-tools wheel（PyPI 上 12.2.1 只有 sdist，本地打成纯 Python wheel）----
if [ "$NEW_BUILD" = 1 ]; then
    # frida-tools 13+ 在 PyPI 上有官方纯 Python wheel（sdist 用 meson-python 构建）
    $PY -m pip download --no-cache-dir --no-deps --only-binary=:all: \
        -d "$WHEELS" "frida-tools==$TOOLS_VERSION"
else
    $PY -m pip wheel --no-build-isolation --no-deps --no-cache-dir --no-binary frida-tools \
        -w "$WHEELS" "frida-tools==$TOOLS_VERSION"
fi

# ---- 其余依赖：只取 wheel，frida/frida-tools 固定为本地产物 ----
$PY -m pip download --no-cache-dir --only-binary=:all: \
    --find-links "$WHEELS" -d "$WHEELS" \
    "frida==$FRIDA_VERSION" "frida-tools==$TOOLS_VERSION"
ls -la "$WHEELS"

# ---- 干净 venv 自检（不使用系统 site-packages）----
rm -rf /tmp/venv
$PY -m venv --without-pip /tmp/venv
VPIP="$PY -m pip --python /tmp/venv/bin/python"
$VPIP install --no-index --no-cache-dir --only-binary=:all: \
    --find-links "$WHEELS" "frida==$FRIDA_VERSION" "frida-tools==$TOOLS_VERSION"
{
    /tmp/venv/bin/python -c "import frida, sys; print('python', sys.version.split()[0]); print('frida.__version__', frida.__version__); print('frida module', frida.__file__); assert frida.__version__ == '$FRIDA_VERSION'; m = frida.get_device_manager(); print('devices', [d.type for d in frida.enumerate_devices()])"
    /tmp/venv/bin/frida --version
    /tmp/venv/bin/frida-ps --help
    /tmp/venv/bin/frida-ps --version
    /tmp/venv/bin/frida-ls-devices
    $VPIP check
    $VPIP list
} 2>&1 | tee "$OUT/logs/venv-selftest.log"
grep -q "^frida.__version__ $FRIDA_VERSION" "$OUT/logs/venv-selftest.log"
grep -q "No broken requirements found." "$OUT/logs/venv-selftest.log"

# ---- 17.x：预编译 ObjC / Swift / Java 桥（iife，挂到 globalThis）----
if [ "$NEW_BUILD" = 1 ]; then
    /tmp/venv/bin/python -c "import frida; assert hasattr(frida, 'Compiler'), 'no frida.Compiler'"
    OBJC_BRIDGE_VERSION="${OBJC_BRIDGE_VERSION:-8.0.6}"
    SWIFT_BRIDGE_VERSION="${SWIFT_BRIDGE_VERSION:-3.0.2}"
    JAVA_BRIDGE_VERSION="${JAVA_BRIDGE_VERSION:-7.1.0}"
    rm -rf /src/bridges && mkdir -p /src/bridges "$OUT/bridges" && cd /src/bridges
    npm init -y >/dev/null
    npm install --no-audit --no-fund --save-exact \
        "frida-objc-bridge@$OBJC_BRIDGE_VERSION" \
        "frida-swift-bridge@$SWIFT_BRIDGE_VERSION" \
        "frida-java-bridge@$JAVA_BRIDGE_VERSION"
    # 三个桥分开编（各自 iife，挂各自的全局）。frida-swift-bridge 3.0.2 在 iOS 15.1.1 arm64e 上
    # 初始化就 access violation，和其他桥编在一起会让整段脚本中止，所以 frida-bridges.js 只含 ObjC + Java。
    printf 'import ObjC from "frida-objc-bridge";\nglobalThis.ObjC = ObjC;\n' > objc-entry.js
    printf 'import Java from "frida-java-bridge";\nglobalThis.Java = Java;\n' > java-entry.js
    printf 'import Swift from "frida-swift-bridge";\nglobalThis.Swift = Swift;\n' > swift-entry.js
    # 不压缩：ObjC 桥用 eval 生成调用桩，依赖局部变量名
    for b in objc java swift; do
        /tmp/venv/bin/frida-compile -B iife -S "$b-entry.js" -o "$OUT/bridges/$b.js"
    done
    { cat "$OUT/bridges/objc.js"; printf '\n;\n'; cat "$OUT/bridges/java.js"; } > "$OUT/bridges/frida-bridges.js"
    grep -q 'objc_msgSend' "$OUT/bridges/frida-bridges.js"
    if grep -q 'globalThis.Swift' "$OUT/bridges/frida-bridges.js"; then echo 'Swift leaked into frida-bridges.js'; exit 1; fi
    cat > "$OUT/bridges/versions.json" <<JSON
{"frida-objc-bridge": "$OBJC_BRIDGE_VERSION", "frida-swift-bridge": "$SWIFT_BRIDGE_VERSION", "frida-java-bridge": "$JAVA_BRIDGE_VERSION", "format": "iife", "files": {"frida-bridges.js": ["ObjC", "Java"], "objc.js": ["ObjC"], "java.js": ["Java"], "swift.js": ["Swift"]}, "note": "swift.js crashes at init on iOS 15.1.1 arm64e (frida-swift-bridge 3.0.2); load it only on purpose"}
JSON
    ls -la "$OUT/bridges"
    cd /src
fi

# ---- 构建信息 ----
cat > "$OUT/build-info.env" <<EOF
FRIDA_VERSION=$FRIDA_VERSION
TOOLS_VERSION=$TOOLS_VERSION
FRIDA_COMMIT=$FRIDA_COMMIT
FRIDA_DEPS_VERSION=$DEPS_VERSION
BUILD_MACHINE=$BUILD_MACHINE
ALPINE_RELEASE=$(cat /etc/alpine-release)
MUSL_VERSION=$(apk info -v 2>/dev/null | grep '^musl-[0-9]' | head -1)
GCC_VERSION=$(gcc -dumpfullversion)
PYTHON_VERSION=$($PY -c 'import platform; print(platform.python_version())')
NODE_VERSION=$(node --version)
EOF
cat "$OUT/build-info.env"
EXT_ABS=$(readlink -f "/src/frida-python/$EXT" 2>/dev/null || echo "$EXT")
readelf -d "$EXT_ABS" | grep NEEDED > "$OUT/frida-ext-needed.txt" || true
readelf -l "$EXT_ABS" | grep -i interpreter >> "$OUT/frida-ext-needed.txt" || true
chmod -R a+rwX "$OUT"
