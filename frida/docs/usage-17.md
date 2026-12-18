## 12. 从 Frida 16.1.4 切换到 @FRIDA_VERSION@

客户端和手机上的 frida-server 必须是同一个版本。两端都换，顺序如下。

### 12.1 手机端（frida-server）

- 来源：APT 源 `https://doimty.github.io/`，包名 `re.frida.server`，架构 `iphoneos-arm64e`，是 Frida 官方给 RootHide 打的包（文件在 `jbroot:/usr/sbin/frida-server`、`jbroot:/usr/lib/frida-1.0/frida-agent.dylib`，LaunchDaemon `re.frida.server`）。
- 在 iSH 里经 SSH 执行：

```sh
ssh root 'apt update && apt install -y re.frida.server=@FRIDA_VERSION@'
ssh root '/usr/sbin/frida-server --version'   # 必须输出 @FRIDA_VERSION@
```

- 官方 LaunchDaemon 不带 `-l`，默认只监听 `127.0.0.1:27042`。以前手动起的 `frida-server -l 0.0.0.0:27042` 是旧进程，换版本后先 `ssh root 'killall frida-server'`，让 launchd 拉起新版本；需要其他监听地址时再手动起。

### 12.2 iSH 端（本包）

按第 5 节安装即可。pip 会把 16.1.4 / frida-tools 12.2.1 原地升级成 @FRIDA_VERSION@ / @TOOLS_VERSION@，不需要先卸载。装完：

```sh
frida --version                     # @FRIDA_VERSION@
frida-ps -H 127.0.0.1:27042         # 能列出手机进程即两端匹配
```

### 12.3 回退到 16.1.4

两端一起回：手机 `ssh root 'apt install -y --allow-downgrades re.frida.server=16.1.4'`，iSH 装 Release `frida-v16.1.4` 的包。只回一端会连接失败。

### 12.4 旧脚本要改的地方（17 起移除）

| 16.x 写法 | 17 写法 |
| --- | --- |
| Python `script.exports_sync.foo()` | `script.exports.foo()` |
| `Module.findExportByName(m, n)` / `getExportByName(m, n)` | `Process.getModuleByName(m).findExportByName(n)` / `.getExportByName(n)` |
| `Module.findExportByName(null, n)` | `Module.findGlobalExportByName(n)`（`get…` 同理） |
| `Module.findBaseAddress(m)` / `getBaseAddress(m)` | `Process.getModuleByName(m).base` |
| `Module.getSymbolByName(null, n)` | `Module.getGlobalExportByName(n)` |
| `Module.enumerateExports(m)` 等静态枚举 | `Process.getModuleByName(m).enumerateExports()` |
| `Process.enumerateModulesSync()`、`enumerateXxx({onMatch, onComplete})` | `Process.enumerateModules()` 直接返回数组 |
| `Memory.readU32(p)` / `Memory.writeU32(p, v)` | `p.readU32()` / `p.writeU32(v)` |
| 脚本里的全局 `ObjC` / `Swift` / `Java` | 见第 13 节 |

带模块名的查找不要改成全局查找：同名符号在多个库里时会拿到错的地址。

Python 兼容 16/17 的写法：

```python
exports = getattr(script, "exports_sync", None) or script.exports
```

## 13. 调用方式

### 13.1 命令行（REPL / frida-trace）

frida-tools @TOOLS_VERSION@ 的 REPL 和 frida-trace 自带 ObjC / Swift / Java 桥（懒加载），直接用。**iOS 15.1.1 上别碰 `Swift`**：frida-swift-bridge 3.0.2 一初始化就 access violation（连 `typeof Swift` 都会触发），ObjC 和 Java 不受影响。

```sh
frida-ps -H 127.0.0.1:27042 -a
frida -H 127.0.0.1:27042 -n SpringBoard                 # REPL 里可直接 ObjC.classes…
frida -H 127.0.0.1:27042 -f com.apple.Preferences       # spawn「设置」再进 REPL
frida -H 127.0.0.1:27042 -n SpringBoard -l probe.js     # 在 REPL 里加载脚本
frida-trace -H 127.0.0.1:27042 -n SpringBoard -m '-[NSURL URLWithString:]'
```

### 13.2 Python API + 预编译桥

用 `session.create_script()` 加载自己的脚本时，Frida 17 不再内置桥。本包带了预编译好的桥（iife，未压缩），装在 `/usr/share/frida/bridges/`，版本见同目录 `versions.json`：

| 文件 | 挂的全局 |
| --- | --- |
| `frida-bridges.js` | `ObjC` + `Java`（默认用这个） |
| `objc.js` / `java.js` | 单独的 `ObjC` / `Java` |
| `swift.js` | `Swift`——iOS 15.1.1 arm64e 上初始化即崩，别加载 |

把需要的拼在脚本前面：

```python
import frida

BRIDGES = open("/usr/share/frida/bridges/frida-bridges.js", encoding="utf-8").read()

probe = r"""
rpc.exports = {
  bundleId() {
    return ObjC.classes.NSBundle.mainBundle().bundleIdentifier().toString();
  },
};
"""

device = frida.get_device_manager().add_remote_device("127.0.0.1:27042")
session = device.attach("SpringBoard")   # 「设置」的进程名是 Preferences，见 13.4
script = session.create_script(BRIDGES + "\n" + probe)
script.on("message", lambda m, d: print(m))
script.load()
print(script.exports.bundle_id())   # 17：exports，不是 exports_sync
session.detach()
```

桥是未压缩编译的，别再用压缩工具处理：ObjC 桥用 `eval` 生成调用桩，依赖局部变量名。

### 13.3 自己写 TS/JS 并 import 桥（frida-compile）

本包的 Frida 带 Compiler 后端，`frida-compile` 在 iSH 里可以直接用（需要 `apk add nodejs npm` 来装 npm 包）：

```sh
mkdir probe && cd probe
npm init -y && npm i frida-objc-bridge
cat > agent.js <<'JS'
import ObjC from "frida-objc-bridge";
send(ObjC.classes.UIApplication.sharedApplication().$className);
JS
frida-compile agent.js -o _agent.js
frida -H 127.0.0.1:27042 -n SpringBoard -l _agent.js
```

不要用 npm 上的 `frida-compile` 包（需要 Node 原生 binding，musl 上装不出来），用本包 frida-tools 自带的这个。

### 13.4 attach 的坑

- `frida-ps -a` 显示的是 App 显示名（「设置」），进程名不一样（`Preferences`）。`attach()` 要用进程名或 PID，用显示名会报 `unable to find process with name`。
- 挂在后台的 App 按 PID attach 常超时。先把它切到前台再 attach，或者直接 spawn：`pid = device.spawn(["com.apple.Preferences"]); s = device.attach(pid); …; device.resume(pid)`。
- attach 失败重试一次就停，反复 attach/cancel 会把目标卡住，重启目标 App 可恢复。

### 13.5 换版本后的回归

先跑一次小探针，确认三条都过：`script.exports` 能调、`Process.getModuleByName(...)` 能用、`ObjC.available === true`，再开始新任务。
