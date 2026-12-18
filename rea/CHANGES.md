# rea-ish 版本变化

发布时工作流把当前版本的一节放进 Release 说明。

## 7.0.0-ish.4

变化（相对 rea-v7.0.0-ish.3）：

- Frida 客户端升级到 **17.32.1**（frida-tools 14.13.2，Release `frida-v17.32.1`，包内带预编译的 ObjC / Swift / Java 桥 `/usr/share/frida/bridges/frida-bridges.js` 和 Compiler 后端）：`install.sh --with-frida` 下载 17.32.1 的 musl 包，已装 17.32.1 时跳过；需配合手机上的 frida-server 17.32.1（doimty.github.io APT 源，Frida 官方 RootHide 包）。frida-shim 用到的 Python API 在 16/17 间没有变化；REA 上游本来就是对着 npm frida 17 写的。
- frida-shim：Frida 17 不再给 API 加载的脚本内置 ObjC / Swift / Java 桥；脚本用到这些全局又没自己 import 时，shim 按用到的全局自动把 `/usr/share/frida/bridges/` 下的 `objc.js` / `java.js` 拼在前面（`REA_FRIDA_BRIDGES` 可改目录，置空关闭）。Swift 桥（frida-swift-bridge 3.0.2）在 iOS 15.1.1 arm64e 上初始化即 access violation，默认不拼，`REA_FRIDA_SWIFT=1` 才拼。代价是报错行号后移。
- FRIDA-USAGE.md 写明 attach 的坑：显示名 ≠ 进程名（「设置」是 `Preferences`），后台 App attach 超时要先切前台或 spawn。
- 新增给 agent 看的 Frida 用法 `FRIDA-USAGE.md`（两端版本确认、MCP 工具、Frida 17 API 写法、ObjC 桥、常见报错），`install.sh` 装到 `/usr/share/doc/rea-ish/FRIDA-USAGE.md`。

## 7.0.0-ish.3

变化（相对 rea-v7.0.0-ish.2）：

- **radare2 升级到 6.2.6**（radareorg/radare2，修复 6.2.2 之前打开特制文件可执行任意代码的漏洞）。Alpine 3.21 只有 radare2 5.9.8，所以 6.2.6 在 CI 的 `alpine:3.21`（aarch64，musl）中从源码编译，作为单独附件 `rea-radare2-6.2.6-alpine3.21-aarch64.tar.zst` 发布：装在 `/opt/radare2`（带 rpath，不碰 `/usr`），`/usr/local/bin` 里放 `r2`、`radare2`、`rabin2` 等链接，文件清单在 `/usr/share/doc/rea-radare2/FILES`。
- ish 兼容的编译选项：`-march=armv8-a` 基线指令集；`--without-ptrace-wrap`；不用 libuv / OpenSSL / 系统 capstone（用 radare2 自带的 capstone v5），运行时只依赖 musl；radare2 本身不用 io_uring / seccomp / memfd，`cfg.sandbox` 保持默认关闭。
- **r2ghidra 升级到 6.2.6**，针对上面的 radare2 6.2.6 编译，仍只带 AARCH64、ARM（含 Thumb）、x86（32/64）的 SLEIGH 规格；插件在 `/opt/radare2/lib/radare2/6.2.6/core_ghidra.so`。
- `install.sh`：默认安装 radare2 6.2.6（`--radare2 FILE` 用已下载的包），删除 ish.2 装的 r2ghidra 5.9.8，并卸载 Alpine 的 radare2 5.9.8 包（有漏洞的版本；`--keep-apk-radare2` 保留，此时 `/usr/local/bin` 仍排在 `/usr/bin` 前面）。运行依赖不再 `apk add radare2`。`--no-r2ghidra` / `REA_ISH_NO_R2GHIDRA=1` 照旧。
- `rea-ish`：radare2 引擎（`R2IDA_R2`）和 `execute_rizin_command`（`REA_RIZIN_COMMAND`）固定用 `/opt/radare2/bin/radare2`，不受 PATH 影响；r2ghidra 在 `/opt/radare2/lib/radare2/*/` 下查找。`pdg` 默认、`pdc` 回退不变。
- `r2_ida_mcp.py`：默认用 `/opt/radare2/bin/radare2`；用到的 radare2 JSON（`ij`、`aflj`、`izj`、`iSSj`、`afij`、`pdfj`、`axffj`、`axtj`）在 6.2.6 下由 CI 逐项检查。
- radare2 上游 5.9.8 → 6.2.6 中和大文件相关的改进（来自上游各版本说明，未在 ish 上实测）：`aaa` 的 noreturn 传播从三次方复杂度改掉（上游一例 17 分钟 → 23 秒）；调用约定和 clobbered 寄存器加缓存（约快 20%）；函数/基本块结构变小、基本块改用 RVec；符号过滤只建一次（加载快约 20%）；大文件异常类型查找变快；修复多处 ELF 解析器内存暴涨；`aae` 分块读取减少 ESIL 模拟内存。r2ghidra（`pdg`）本身的开销基本不变。
- CI：新增 radare2 构建 + 测试（全新容器、不装 apk radare2）；第二遍安装测试先 `apk add radare2`（5.9.8）再装，确认被替换；新增 **ish 模拟器测试**：用 AOJIT 录制所用的 CLI ish（与 Minis Root 同一内核、JIT 和补丁）和 App 自带 rootfs，在 ish 里跑 radare2 6.2.6（`r2 -v`、打开 ELF、`aaa`、`pdf`、`pdg`、`r2_ida_mcp.py` 三种伪代码路径），再跑 `install.sh` + `rea-ish decompile`。

## 7.0.0-ish.2

变化（相对 rea-v7.0.0-ish.1）：

- 新增 **r2ghidra**（radareorg/r2ghidra 5.9.8，Ghidra 的 C++ 反编译器做成 radare2 原生插件，无 JVM）：附件 `rea-r2ghidra-5.9.8-alpine3.21-aarch64.tar.zst`，针对 Alpine 3.21 的 `radare2 5.9.8-r0` 编译，只带 AARCH64、ARM（含 Thumb）、x86（32/64）的 SLEIGH 规格。插件装在 radare2 系统插件目录（`/usr/lib/radare2/5.9.8/core_ghidra.so`，规格在同目录 `r2ghidra_sleigh/`），所有用户可用。
- `install.sh` 默认下载、校验（`SHA256SUMS`）并解压 r2ghidra；`--no-r2ghidra` 或 `REA_ISH_NO_R2GHIDRA=1` 跳过，`--r2ghidra FILE` 用已下载的包；radare2 不是 5.9.8 时自动跳过。
- `rea-ish`：装了 r2ghidra 且未设置 `R2IDA_DECOMPILER` 时伪代码用 `pdg`，否则 `pdc`；`rea-ish doctor` 和 `rea-ish --ish-env` 会显示当前伪代码引擎。
- radare2 引擎（`r2_ida_mcp.py`）：`pdg` 报错、无输出或让 radare2 崩溃时自动改用 `pdc`，结果开头注明回退原因。
- CI：新增 r2ghidra 构建 + 测试（aarch64 ELF 及 x86-64、x86、Thumb 目标文件上的 `pdg`），MCP 反编译路径测试 `pdg` / 回退 / `pdc` 三种情况。
- 其余附件按 ish.2 重新生成（内容同 ish.1 外加上述改动）。

## 7.0.0-ish.1

首个版本：radare2 引擎（`pdc` 伪代码）、Frida 16.1.4 shim、stdio / HTTP MCP。
