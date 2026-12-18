# rea-ish：REA 逆向工程智能体 — Minis Root / iSH Alpine

把 [REA（rea-agents，"Reverse Engineer Anything"）](https://github.com/morluto/rea) 7.0.0 适配到 Minis Root 内置的 ish（Alpine Linux 3.21 aarch64，musl），作为 MCP 服务器给 Minis 的 AI 助手使用。
在 GitHub Actions 免费 arm64 runner（`ubuntu-24.04-arm`）上的 `alpine:3.21` 容器里构建、测试，并以 Release [`rea-v7.0.0-ish.2`](https://github.com/doimty/minis-ish/releases/tag/rea-v7.0.0-ish.2) 发布（上一版 [`rea-v7.0.0-ish.1`](https://github.com/doimty/minis-ish/releases/tag/rea-v7.0.0-ish.1) 保留；变化见 [`CHANGES.md`](CHANGES.md)）。

本目录**不是** REA 的 fork：上游源码不放进仓库，构建时按 `UPSTREAM` 拉取 `morluto/rea` tag `rea-agents-7.0.0`（校验提交 `fc6867c5145d81031fe7637a56b75e4b720f20c9`），再打上 `patches/` 并覆盖 `overlay/`。

## 与上游的差别

上游 REA 依赖 Ghidra / Hopper / IDA、JVM、npm `frida` 17 的 glibc 预编译件和 ptrace 调试器，这些在 ish 上都不可用。rea-ish 做了这些替换：

| 上游 | rea-ish |
| --- | --- |
| Ghidra / Hopper / IDA 静态分析引擎 | **radare2 6.2.6**（Alpine 3.21 只有 5.9.8，有 6.2.2 才修复的“打开特制文件可执行代码”漏洞，所以在 CI 的 `alpine:3.21` 中从源码编译，装在 `/opt/radare2`）。`overlay/ish/r2-ida-mcp/r2_ida_mcp.py` 伪装成 ida-pro-mcp 2.x 的 "database supervisor" 协议，REA 自带的 IDA provider 直接驱动它；引擎类工具 57 个中 23 个可用（函数列表、反汇编、伪代码、callees、xrefs、字符串、所在函数查询、函数档案等）。原始 radare2 命令走 `execute_rizin_command`（`iS` 段、`px` 读字节、`/x` 搜索、`wx` 打补丁等） |
| npm `frida` 17（glibc） | **frida-shim**（`overlay/ish/frida-shim`）：实现 REA 用到的 frida-node API，后端是 Frida **17.32.1** Python 绑定（Release [`frida-v17.32.1`](https://github.com/doimty/minis-ish/releases/tag/frida-v17.32.1)），连接手机上的 frida-server 17.32.1 |
| Ghidra 反编译器（JVM 版 Ghidra） | **r2ghidra** 6.2.6：Ghidra 的 C++ 反编译器做成 radare2 原生插件（`pdg`，无 JVM），针对上面的 radare2 6.2.6 编译，带 AARCH64 / ARM（含 Thumb）/ x86（32/64）的 SLEIGH 规格。装了就默认用它出伪代码，失败时回退 radare2 自带的 `pdc` |
| `@lydell/node-pty` glibc 预编译件 | node-pty 1.1.0 在 musl 下**从源码编译** |
| 主机检查只认 apt/dnf/pacman | `patches/0001`：接受 Alpine 为 REA 主机；新增 `REA_MCP_HIDDEN_TOOLS`，从 `tools/list` 中隐藏指定工具 |
| — | `rea-ish` 启动器：设置 radare2/Frida/小内存默认值，按 `hidden-tools.txt` 和已安装命令隐藏在 ish 上必然失败的工具 |

## 安装（在 Minis 的 ish 终端里，root）

在线安装（下载 Release 包并校验 `SHA256SUMS`）：

```sh
wget -O install.sh https://github.com/doimty/minis-ish/releases/download/rea-v7.0.0-ish.4/install.sh
sh install.sh                 # 装 REA + radare2 6.2.6 + r2ghidra
sh install.sh --no-r2ghidra   # 不装 r2ghidra（伪代码用 pdc）
sh install.sh --with-frida    # 同时装 Frida 17.32.1 客户端（frida-v17.32.1 的 ZIP）
```

离线安装：把 Release 中的 `install.sh`、`rea-ish-7.0.0-ish.4-alpine3.21-aarch64.tar.zst`、`rea-radare2-6.2.6-alpine3.21-aarch64.tar.zst`、`rea-r2ghidra-6.2.6-alpine3.21-aarch64.tar.zst`、`SHA256SUMS` 放在同一目录：

```sh
sh install.sh --bundle rea-ish-7.0.0-ish.4-alpine3.21-aarch64.tar.zst
```

包旁边有 `SHA256SUMS` 时安装器会先校验。离线安装仍需要 `apk add` 运行依赖；完全断网时先装好依赖再加 `--no-apk`。

`install.sh` 选项：`--bundle FILE`（使用已下载的包）、`--with-frida`、`--no-apk`（运行依赖已装好时跳过 `apk add`）、`--radare2 FILE`（使用已下载的 radare2 包）、`--r2ghidra FILE`（使用已下载的 r2ghidra 包）、`--no-r2ghidra`（不装 r2ghidra，也可设 `REA_ISH_NO_R2GHIDRA=1`）、`--keep-apk-radare2`（不卸载 Alpine 的 radare2 5.9.8）。

安装器会：检查 Linux / aarch64 / Alpine（3.21）/ root → `apk add nodejs npm python3 procps-ng file binutils jq libstdc++ zstd tar ca-certificates curl` → 检查 Node.js 版本 → 解压到 `/opt/rea-ish`，链接 `/usr/local/bin/rea-ish` → 安装 radare2 6.2.6 到 `/opt/radare2`（先删掉 ish.2 装的 r2ghidra 5.9.8，并 `apk del radare2` 卸载 Alpine 的 5.9.8，除非 `--keep-apk-radare2`）→ 安装 r2ghidra（radare2 必须是 6.2.6，否则跳过）→ 安装 REA 技能（`~/.agents/skills/reverse-engineer-anything`）→ 运行 `rea-ish doctor`。

- 离线包约 20 MB，安装后约 160 MB（不含 apk 依赖）。
- radare2 包约 9.3 MB（解压后约 43 MB：`/opt/radare2` 的 bin、lib、share，无头文件），`/usr/local/bin` 里放 `r2`、`radare2`、`rabin2`、`rasm2`、`rax2` 等链接（Alpine 默认 PATH 中 `/usr/local/bin` 在 `/usr/bin` 前）；库用 rpath 找，不需要 `LD_LIBRARY_PATH`；运行时只依赖 musl。文件清单在 `/usr/share/doc/rea-radare2/FILES`。`rea-ish` 和 `r2_ida_mcp.py` 直接用 `/opt/radare2/bin/radare2`，不受 PATH 影响。
- r2ghidra 包约 6.3 MB（插件 5.2 MB + SLEIGH 规格 5.1 MB），装到 radare2 系统插件目录：`/opt/radare2/lib/radare2/6.2.6/core_ghidra.so` 和同目录 `r2ghidra_sleigh/`（SLEIGH 规格），文件清单在 `/usr/share/doc/rea-r2ghidra/FILES`。
- 卸载：`rm -rf /opt/rea-ish /usr/local/bin/rea-ish ~/.config/rea-ish`；r2ghidra：`xargs rm -f < /usr/share/doc/rea-r2ghidra/FILES`；radare2：`xargs rm -f < /usr/share/doc/rea-radare2/FILES && rm -rf /opt/radare2`。
- 只卸 r2ghidra 后 `rea-ish` 自动回到 `pdc`。
- 检查：`rea-ish doctor`、`rea-ish --ish-env`（打印生效的环境变量和隐藏工具数）。

## 在 Minis 中配置 MCP

两种方式，示例文件在 [`minis/`](minis/)。

**stdio**（推荐，Minis 自己启动进程）— [`minis/mcp-stdio.json`](minis/mcp-stdio.json)：

```json
{
  "mcpServers": {
    "rea": {
      "command": "/usr/local/bin/rea-ish",
      "args": ["mcp"],
      "env": { "REA_FRIDA_REMOTE": "127.0.0.1:27042" }
    }
  }
}
```

**本地 HTTP** — [`minis/mcp-http.json`](minis/mcp-http.json)：先在 ish 中运行
`REA_FRIDA_REMOTE=127.0.0.1:27042 rea-ish mcp --http --port 8765`，再把 `http://127.0.0.1:8765/mcp` 配为 HTTP MCP 服务器。

`REA_FRIDA_REMOTE` 是手机上 frida-server 17.32.1 的地址；不用 Frida 可以删掉。启动器的所有默认值都只在变量未设置时生效，可在 `env` 中覆盖，常用的有：

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `REA_FRIDA_REMOTE` | 未设置 | frida-server `host:port`；设置后 REA 的 `local` 设备指向它 |
| `REA_FRIDA_BRIDGES` | `/usr/share/frida/bridges` | 桥目录：脚本用到 `ObjC`/`Java` 时自动拼上 `objc.js`/`java.js`；设为空字符串关闭 |
| `REA_FRIDA_SWIFT` | 未设置 | 设为 `1` 才拼 `swift.js`（iOS 15.1.1 上 frida-swift-bridge 3.0.2 初始化即崩） |
| `REA_ISH_HEAP_MB` | `768` | Node `--max-old-space-size` |
| `REA_ISH_R2_TIMEOUT_MS` | `1800000` | radare2 引擎单次调用上限 |
| `R2IDA_DECOMPILER` | 装了 r2ghidra 为 `pdg`，否则 `pdc` | 伪代码命令（`pdg` / `pdc`，装了 r2dec 可用 `pdd`）。`pdg` 报错、无输出或让 radare2 崩溃时，该函数自动改用 `pdc`，结果开头注明原因 |
| `SLEIGHHOME` | r2ghidra 插件旁的 `r2ghidra_sleigh` | r2ghidra 的 SLEIGH 规格目录 |
| `REA_MCP_HIDDEN_TOOLS` | 由 `hidden-tools.txt` 生成 | 设置后完全替换隐藏列表（设为空字符串则不隐藏） |

## Frida 用法（agent 必读）

Frida 17 的脚本写法、ObjC 桥怎么用、怎么确认两端版本，写在 [`overlay/ish/FRIDA-USAGE.md`](overlay/ish/FRIDA-USAGE.md)，装好后在 `/usr/share/doc/rea-ish/FRIDA-USAGE.md`，让 Minis 的 agent 用 Frida 前先读它。要点：

- 两端都是 17.32.1（iSH `frida --version`，手机 `frida-server --version`），MCP 环境变量 `REA_FRIDA_REMOTE=127.0.0.1:27042`。
- 脚本按 Frida 17 API 写（`Process.getModuleByName(m).getExportByName(n)`、`Module.getGlobalExportByName(n)`、`p.readU32()` 等）。
- 脚本里直接用 `ObjC` / `Java`：shim 按用到的全局，自动把 `/usr/share/frida/bridges/` 下的 `objc.js` / `java.js` 拼在前面（`REA_FRIDA_BRIDGES=` 置空关闭，或指向别的目录）。Swift 桥在 iOS 15.1.1 上初始化即崩，默认不拼（`REA_FRIDA_SWIFT=1` 才拼）。
- attach 用进程名（「设置」是 `Preferences`）或 PID；后台 App 先切前台或 spawn。

## 工具可用性

在 Alpine 3.21 aarch64 上的实测（CI 每次构建都会重跑）：

- HTTP MCP 列出 **141** 个工具，装了 Frida 17.32.1 Python 客户端后 **150** 个。stdio MCP 跑通 18 个核心调用（打开二进制、函数列表、反汇编、伪代码、callees、xrefs、字符串等）。伪代码路径按 `pdg`、`pdg` 失败回退、`pdc` 三种情况测试；r2ghidra 另在全新容器中对 aarch64 ELF 以及 x86-64、x86、Thumb 目标文件跑 `pdg`。
- **可用**：radare2 引擎类工具（57 个中 23 个）、`execute_rizin_command`、`inspect_with_objdump`、REA 的文件/归档/字符串/正则/熵等通用分析、工作区与报告类工具、Frida 会话类工具（`list_frida_devices`、`start_frida_session`、`load_frida_script`、`instrument_with_frida` 等，需 Frida 客户端 + 手机 frida-server 17.32.1）。
- **始终隐藏**（`overlay/ish/hidden-tools.txt`，在 ish 上必然失败）：radare2 profile 不支持的 Hopper/Ghidra 文档工具、macOS 主机工具（Mach-O/codesign/ObjC/UI 观察等）、gdb / rizin 调试会话与 Cutter、JVM 引擎（jadx、apktool、JEB）、Chromium/Electron 实时抓取、桌面构建机、仅 x86-64 或依赖 Node 24 SQLite 的工具。
- **按需隐藏**（命令装上即出现）：`adb`、`tshark`、`sigrok-cli`、binwalk（`REA_BINWALK_COMMAND`）、`wasm-objdump`、`yara`、`objdump`、radare2，以及 Frida Python 客户端。

## 限制

- **尚未在真机 Minis / iSH 上测试**。CI 在 Alpine 3.21 aarch64 容器中通过：doctor 健康；stdio MCP 18 个核心调用；HTTP MCP 141 个工具（含 Frida 150 个）；frida-shim 对 mock 7/7，真实 Frida 17.32.1 客户端导入 2/2。另在 **ish 模拟器**（`ish-guest` job：与 Minis Root 同一 ish 内核、JIT 和补丁的命令行版，在 macOS runner 上跑，App 自带 rootfs）中通过：radare2 6.2.6 `r2 -v`、打开 ELF、`aaa` + `pdf`、`pdg`、`r2_ida_mcp.py` 的 `pdg` / 回退 / `pdc`，以及替换 apk radare2 5.9.8 的 `install.sh --bundle` 和 `rea-ish decompile`（测试用的是小 ELF；runner 是 Apple M 系列 CPU，手机上会慢得多）。Frida 在 ish 里没有测。
- radare2 找不到某些**直接调用者**（callers / 交叉引用不如 IDA、Ghidra 完整）。伪代码装了 r2ghidra 时是 Ghidra 反编译器的输出（类型、变量依赖 radare2 的分析，不如完整 Ghidra 工程），否则为 `pdc` 水平。
- r2ghidra 对大函数很吃内存和时间；单次调用仍受 `REA_ISH_R2_TIMEOUT_MS` 限制，内存紧张或太慢时设 `R2IDA_DECOMPILER=pdc`。r2ghidra 只认同版本的 radare2（6.2.6）；两者一起发布、一起升级。`~/.local/share/radare2/plugins` 里自己装的旧版插件（如 r2pm 装的 5.9.8 插件）会和 6.2.6 不兼容，需删除。
- Frida：shim 的设备、进程、会话、脚本流程只对 mock（`overlay/ish/tests/fake_frida`）测过；CI 中真实的 Frida 17.32.1 Python 客户端能通过 shim 加载并枚举本机设备，但**从未连接真实 frida-server**。客户端 17.32.1 必须配合 frida-server 17.32.1。
- iSH 中没有 ptrace，**调试器（gdb、rizin 调试）不可用**；ish 是模拟器，大二进制的分析会很慢，必要时调大 `REA_ISH_R2_TIMEOUT_MS`。

## 构建

工作流：[`.github/workflows/rea-build.yml`](../.github/workflows/rea-build.yml)。先跑 `radare2` job，再跑主构建（需要它的产物），最后 `ish-guest` job 在真 ish 里测试。`rea/**` 或工作流文件改动推到 main 时自动构建；手动触发（`workflow_dispatch`，输入 `release` 默认 false）或推送 tag `rea-v*` 时另外发布 Release。

0. `scripts/build-radare2.sh`（`alpine:3.21` 容器，不装 apk radare2）：克隆 radare2 `6.2.6` 并校验提交 → `CFLAGS="-O2 -march=armv8-a -fstack-clash-protection" ./configure --prefix=/opt/radare2 --with-rpath --without-ptrace-wrap`（自带 capstone v5，无 libuv / OpenSSL）→ `make install` → 去掉头文件、静态库、man，strip → 打成 `rea-radare2-6.2.6-alpine3.21-aarch64.tar.zst`（解压到 `/`，含 `/usr/local/bin` 链接）。同一容器里接着跑 `scripts/build-r2ghidra.sh`：克隆 r2ghidra `6.2.6` 并校验提交 → 对 `/opt/radare2` 的头文件配置 → 处理器列表用上游 `ghidra-processors.txt.x86arm`（AARCH64、ARM、x86）→ 编插件和 `.sla` → 打成 `rea-r2ghidra-6.2.6-alpine3.21-aarch64.tar.zst`。`scripts/test-radare2.sh` 在全新容器里只解压这两个包：检查版本、路径、只依赖 musl、`aaa` / `pdf`、`r2_ida_mcp.py` 读的 JSON 字段（`ij`、`aflj`、`izj`、`iSSj`、`afij`、`pdfj`、`axffj`、`axtj`）和 `-q0` 管道协议，再用 gcc / clang 编测试目标跑 `pdg`。结果按 `UPSTREAM` 和两个构建脚本缓存。
1. `scripts/build-package.sh`（runner 本机，Node 24.22.1 = 上游 `.nvmrc`；上游源码构建脚本要求这个版本，Alpine 3.21 的 Node 22 不行，产物是纯 JS）：浅克隆上游 tag 并校验提交 → 打补丁、覆盖 overlay → `npm ci`、编译 TypeScript、生成技能元数据 → 去掉 bundleDependencies / shrinkwrap 和 npm `frida` → `npm pack` 得到 `rea-agents-7.0.0-ish.4.tgz`。
2. `scripts/bundle-alpine.sh`（`alpine:3.21` 容器）：装进 `/opt/rea-ish`（依赖按 musl 解析）、从源码编 node-pty、用 frida-shim 替换 `frida` 模块、写 `BUILD-INFO.json`，打成 `rea-ish-7.0.0-ish.4-alpine3.21-aarch64.tar.zst`（解压到 `/`）。
3. `scripts/test-alpine.sh`（**全新** `alpine:3.21` 容器）：按用户流程 `install.sh --bundle` 安装（连同旁边的 radare2 和 r2ghidra 包）→ doctor → 伪代码引擎（`pdg` / 回退 / `pdc`） → gcc 编测试 ELF → stdio MCP 冒烟（含隐藏工具检查）→ CLI 反编译 → frida-shim（mock）→ Frida 走 REA MCP（mock）→ HTTP MCP。随后在另一个全新容器里先 `apk add radare2`（Alpine 的 5.9.8）、再用 `install.sh --with-frida`（真实下载 `frida-v17.32.1` 的 ZIP）跑一遍，确认 apk radare2 被卸载替换、Frida 客户端能被 shim 加载、Frida 工具出现。
3b. `ish-guest` job（`macos-26`）：用 `aojit/scripts/build_recorder.sh` 编出的 CLI ish（`aojit/images.json` 里的 ish-arm64 提交 + Minis Root 的补丁，JIT 开，与 App 同一内核；与 AOJIT 录制共用缓存）和 `aojit/scripts/prepare_rootfs.sh` 做的 App rootfs（Alpine 3.21 minirootfs），在 ish 里：`apk add` 运行依赖 → 解压两个包 → `r2 -v`、打开 ELF、`aaa`、`pdf`、`pdg` → `r2_ida_mcp.py` 的 `pdg` / 回退 / `pdc` → 再在装了 apk radare2 5.9.8 的同一 rootfs 上跑 `install.sh --bundle` 和 `rea-ish decompile`（`scripts/test-ish-guest.sh`）。不录制 AOJIT。
4. 上传 artifact；发布时生成 `SHA256SUMS` 并上传到 Release，说明取自 [`CHANGES.md`](CHANGES.md) 中当前版本一节。

本地：第 1 步在任意 Linux 上用 Node 24.22.1 执行，第 2、3 步在 Alpine 3.21 aarch64（root）中执行：

```sh
OUT=$PWD/out sh rea/scripts/build-radare2.sh && OUT=$PWD/out sh rea/scripts/build-r2ghidra.sh   # Alpine 3.21
OUT=$PWD/out sh rea/scripts/build-package.sh                                   # Node 24.22.1
OUT=$PWD/out sh rea/scripts/bundle-alpine.sh out/rea-agents-7.0.0-ish.4.tgz   # Alpine 3.21
OUT=$PWD/out sh rea/scripts/test-alpine.sh out/rea-ish-7.0.0-ish.4-alpine3.21-aarch64.tar.zst
```

## Release `rea-v7.0.0-ish.4`

| 附件 | 内容 |
| --- | --- |
| `rea-ish-7.0.0-ish.4-alpine3.21-aarch64.tar.zst` | 离线安装包（`/opt/rea-ish`，含 musl 依赖） |
| `rea-radare2-6.2.6-alpine3.21-aarch64.tar.zst` | radare2 6.2.6（`/opt/radare2` + `/usr/local/bin` 链接），Alpine 3.21 aarch64 musl |
| `rea-r2ghidra-6.2.6-alpine3.21-aarch64.tar.zst` | r2ghidra 插件 + SLEIGH 规格（AARCH64 / ARM / x86），对应上面的 radare2 6.2.6 |
| `rea-agents-7.0.0-ish.4.tgz` | 打过补丁的 npm 包（不含依赖） |
| `install.sh` | 安装器 |
| `mcp-stdio.json`、`mcp-http.json` | Minis MCP 配置示例 |
| `SHA256SUMS` | 以上附件的 sha256 |

## 目录

```
rea/
  UPSTREAM                         上游仓库、tag、提交，rea-ish 版本，radare2 / r2ghidra 版本
  CHANGES.md                       版本变化（Release 说明取自这里）
  LICENSE, NOTICE                  MIT 许可证与修改说明
  patches/0001-…patch              Alpine 主机 + REA_MCP_HIDDEN_TOOLS
  overlay/ish/bin/rea-ish          启动器
  overlay/ish/r2-ida-mcp/          radare2 → ida-pro-mcp 协议
  overlay/ish/frida-shim/          npm frida API → Frida 17.32.1 Python
  overlay/ish/hidden-tools.txt     在 ish 上隐藏的工具
  overlay/ish/tests/               MCP / Frida 测试（含 fake_frida）
  scripts/                         build-radare2 / build-r2ghidra / test-radare2 / build-package / bundle-alpine / test-alpine / test-ish-guest / install
  minis/                           Minis MCP 配置示例
```

## 许可证与上游

- 本目录（`rea/`）采用 **MIT** 许可证（[`LICENSE`](LICENSE)），与仓库其余部分的 GPL-3.0 分开。修改说明见 [`NOTICE`](NOTICE)。
- 上游：[morluto/rea](https://github.com/morluto/rea)，tag `rea-agents-7.0.0`，MIT，Copyright (c) 2026 morluto。构建产物保留上游的 `LICENSE`、`THIRD_PARTY_NOTICES.md`、`DISCLAIMER.md` 和 `licenses/`。
- Release 附件 `rea-radare2-…tar.zst` 分发 [radareorg/radare2](https://github.com/radareorg/radare2) 6.2.6 的二进制（**LGPL-3.0**，含其自带的 capstone、sdb、QuickJS 等组件，各自许可证；源码见该 tag），许可证文本装在 `/usr/share/doc/rea-radare2/`。未修改。
- Release 附件 `rea-r2ghidra-…tar.zst` 分发 [radareorg/r2ghidra](https://github.com/radareorg/r2ghidra) 6.2.6 的二进制（**LGPL-3.0**，源码见该 tag）及其内含的 Ghidra 反编译器和 SLEIGH 规格（[ghidra-native](https://github.com/radareorg/ghidra-native)，来自 NSA Ghidra，**Apache-2.0**）；许可证文本装在 `/usr/share/doc/rea-r2ghidra/`。未修改。
- 运行时使用但不随本目录分发：Frida（wxWindows Library Licence 3.1）、Node.js（MIT）、Python（PSF），来自 Alpine 包或 `frida-v17.32.1` Release。
