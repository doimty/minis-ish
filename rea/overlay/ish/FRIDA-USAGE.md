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

## ObjC / Swift / Java

Frida 17 不再把桥内置进 API 加载的脚本。rea-ish 的 shim 会自动处理：脚本里用到 `ObjC.` / `Swift.` / `Java.`、又没有自己 import 桥时，自动把 `/usr/share/frida/bridges/frida-bridges.js`（frida-v17.32.1 包里预编译的三个桥）拼在脚本前面。所以直接写：

```js
send(ObjC.available);
const app = ObjC.classes.UIApplication.sharedApplication();
send(app.$className);
Interceptor.attach(ObjC.classes.NSURL["+ URLWithString:"].implementation, {
  onEnter(args) { send("URL " + new ObjC.Object(args[2]).toString()); }
});
```

- 报 `ObjC is not defined`：说明桥文件不在（客户端不是 frida-v17.32.1 包装的），或设置了 `REA_FRIDA_BRIDGES=`（空值=关掉自动拼接）。
- 因为前面拼了桥，脚本报错的行号会往后偏（桥约 1.9 万行）；看报错里的函数名和消息定位。
- 已经用 frida-compile 编过、自己 import 了桥的脚本不会被重复拼接。
- App 在后台时 attach 常超时：先把目标切到前台再 attach；attach 失败重试一次就停，别反复试。

## 不经 MCP、直接用命令行

```sh
frida -H 127.0.0.1:27042 -n 设置                         # REPL 自带 ObjC
frida-trace -H 127.0.0.1:27042 -n 设置 -m '-[NSURL URLWithString:]'
```

完整的 Frida 切换说明和 Python API 示例见 `/usr/share/doc/frida/USAGE.md`。
