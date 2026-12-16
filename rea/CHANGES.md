# rea-ish 版本变化

发布时工作流把当前版本的一节放进 Release 说明。

## 7.0.0-ish.4

变化（相对 rea-v7.0.0-ish.3）：

- **安全修复 CVE-2026-145173**（radareorg/radare2#27494，影响 radare2 6.1.6–6.2.6）：打开特制的 radare2 二进制项目（以 `RPRJ` 开头的文件，改名成 `.bin` 也一样，自动识别，无需 `-p`/`-A`）时，项目 MAPS 里的 `r2pipe://<命令>` 等 io URI 会被直接打开，`r2pipe://` 会经 `system(3)` 执行任意命令。把上游修复提交 [`e7cd9b8`](https://github.com/radareorg/radare2/commit/e7cd9b81761576e359f9528e1797b7c9f716b19e)（`libr/core/p/newprj/maps.inc.c`：项目映射只允许本地文件和 `malloc://`、`hex://`、`null://`、`sparse://`、`ihex://`、`xalz://`、`zip://`，其余跳过并警告 `Skipping project map with disallowed URI handler`）作为 `rea/patches/radare2/0001-…patch` 打到 radare2 6.2.6 上（原样干净应用；上游同提交里的 `test/db` 用例依赖 radare2-testbins，未带）。
- radare2 附件改名为 **`rea-radare2-6.2.6-p1-alpine3.21-aarch64.tar.zst`**（`p1` = 打了上面的补丁；`r2 -v` 仍显示 6.2.6，ABI 不变），`BUILD-INFO.json` 里 `version`/`patches` 记录补丁。`install.sh` 下载新附件并替换已装的 `/opt/radare2`。
- r2ghidra 不受影响（不涉及项目加载），仍是 `rea-r2ghidra-6.2.6-…`，针对打过补丁的 radare2 重新编译。
- CI：radare2 测试和 ish 模拟器测试新增回归检查：上游 PoC（命令换成 `touch /tmp/r2-pwn1`）打开后不得创建该文件，且必须出现上述警告。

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
