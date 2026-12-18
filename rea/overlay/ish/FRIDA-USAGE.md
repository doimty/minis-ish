# rea-ish 的 Frida 用法（给 agent 看）

装好后也在 `/usr/share/doc/rea-ish/FRIDA-USAGE.md`。

## 前提

- iSH 里是 Frida **17.32.1** Python 客户端（`sh install.sh --with-frida`，来自 Release `frida-v17.32.1`），手机上是 **frida-server 17.32.1**（doimty.github.io APT 源的 `re.frida.server`，官方 RootHide 包）。两端版本必须完全一致，先确认：

```sh
frida --version                                 # 17.32.1
ssh root '/usr/sbin/frida-server --version'     # 17.32.1
frida-ps -H 127.0.0.1:27042                     # 能列进程 = 两端通
```

- MCP 配置里要有 `REA_FRIDA_REMOTE=127.0.0.1:27042`（见 README「在 Minis 中配置 MCP」）。设置后 REA 的 `local` 设备就是手机上的 frida-server；没设置时 Frida 工具只能看到 iSH 自己。
- 没装 Frida 客户端时，Frida 类工具会被隐藏；装完要重启 MCP 才会出现（150 个工具）。

## 常用 MCP 工具

- `list_frida_devices`：确认 `local` 指向 `127.0.0.1:27042`。
- `start_frida_session`：按进程名或 pid attach，或 spawn 一个 bundle id。
- `load_frida_script`：往会话里加载 JS，消息经 `send()` 回传。
- `instrument_with_frida`：一次性 attach + 加载 + 收集。

## 写脚本：Frida 17 的规矩

脚本按 Frida 17 的 API 写，16 的写法会直接报错：

- 模块内找导出：`Process.getModuleByName("libsystem_c.dylib").getExportByName("open")`
- 全局找导出：`Module.getGlobalExportByName("open")`（以前的 `Module.findExportByName(null, …)`）
- 模块基址：`Process.getModuleByName(name).base`
- 枚举：`Process.enumerateModules()`、`module.enumerateExports()` 直接返回数组，没有 `…Sync` 和 `{onMatch, onComplete}`
- 读写内存：`ptr(addr).readU32()`、`p.writeU32(v)`，没有 `Memory.readU32(p)`
- 带模块名的查找不要改成全局查找，同名符号会拿错地址。

## ObjC / Java（Swift 别用）

Frida 17 不再把桥内置进 API 加载的脚本。rea-ish 的 shim 会自动处理：脚本里用到 `ObjC.` / `Java.`、又没有自己 import 桥时，自动把 `/usr/share/frida/bridges/` 下对应的 `objc.js` / `java.js`（frida-v17.32.1 包里预编译的桥）拼在脚本前面。所以直接写：

```js
send(ObjC.available);
const app = ObjC.classes.UIApplication.sharedApplication();
send(app.$className);
Interceptor.attach(ObjC.classes.NSURL["+ URLWithString:"].implementation, {
  onEnter(args) { send("URL " + new ObjC.Object(args[2]).toString()); }
});
```

- **不要用 `Swift`**：frida-swift-bridge 3.0.2 在 iOS 15.1.1 arm64e 上一初始化就 access violation（`getFullTypeName → getModuleContext → get flags`）。shim 默认不拼 Swift 桥，脚本里写了 `Swift.` 会得到 `Swift is not defined`。确实要试时设 `REA_FRIDA_SWIFT=1`，崩了别重试。命令行 REPL 里也别碰 `Swift`（连 `typeof Swift` 都会崩），ObjC 不受影响。
- 报 `ObjC is not defined`：桥文件不在（客户端不是 frida-v17.32.1 包装的），或设置了 `REA_FRIDA_BRIDGES=`（空值=关掉自动拼接）。
- 因为前面拼了桥，脚本报错的行号会往后偏（ObjC 桥约 1 万行）；看报错里的函数名和消息定位。
- 已经用 frida-compile 编过、自己 import 了桥的脚本不会被重复拼接。

## attach 的坑

- `frida-ps -a` 显示的是 App 显示名，进程名不同：「设置」的进程名是 `Preferences`。按名字 attach 要用进程名，否则报 `unable to find process with name`；最稳是用 PID 或 bundle id spawn。
- 挂在后台的 App 按 PID attach 常超时。先把它切到前台，或者 spawn（`com.apple.Preferences` 这类 bundle id）后再 attach。
- attach 失败重试一次就停，反复 attach/cancel 会把目标卡住，重启目标 App 可恢复。
- SpringBoard 可以直接 attach，适合先验证链路。

## 不经 MCP、直接用命令行

```sh
frida -H 127.0.0.1:27042 -n SpringBoard                  # REPL 自带 ObjC，别碰 Swift
frida -H 127.0.0.1:27042 -f com.apple.Preferences        # spawn「设置」
frida-trace -H 127.0.0.1:27042 -n SpringBoard -m '-[NSURL URLWithString:]'
```

完整的 Frida 切换说明和 Python API 示例见 `/usr/share/doc/frida/USAGE.md`。
