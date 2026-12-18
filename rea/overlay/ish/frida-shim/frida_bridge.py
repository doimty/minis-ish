#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 doimty
"""JSON-lines bridge from rea-ish's `frida` Node shim to the frida Python
bindings (frida 17.32.1 from doimty/minis-ish release frida-v17.32.1).

stdin : {"id": n, "op": "...", "args": {...}}
stdout: {"id": n, "result": ...} | {"id": n, "error": {"type", "message"}}
        {"event": "message", "script": h, "message": {...}, "data": b64|null}
        {"event": "detached", "session": h, "reason": "..."}
        {"event": "ready", "frida": "<version>"}
"""
from __future__ import annotations

import base64
import json
import os
import re
import sys
import threading

_out_lock = threading.Lock()


def emit(obj):
    line = json.dumps(obj, ensure_ascii=False, separators=(",", ":"), default=str)
    with _out_lock:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


try:
    import frida  # noqa: E402
except Exception as exc:  # noqa: BLE001
    emit({"event": "fatal", "error": {"type": type(exc).__name__,
                                      "message": "frida Python module is unavailable: %s" % exc}})
    sys.exit(3)


# Frida 17 no longer bundles the ObjC / Swift / Java bridges into scripts
# created through the API. The frida-v17.32.1 bundle installs prebuilt iife
# builds in /usr/share/frida/bridges (objc.js -> ObjC, java.js -> Java,
# swift.js -> Swift). Prepend the ones a script uses when it does not import a
# bridge itself. Swift is opt-in (REA_FRIDA_SWIFT=1): frida-swift-bridge 3.0.2
# hits an access violation at init on iOS 15.1.1 arm64e.
# REA_FRIDA_BRIDGES=<dir> overrides the directory, REA_FRIDA_BRIDGES= (empty) disables.
_BRIDGES_DEFAULT = "/usr/share/frida/bridges"
_bridges_cache = {}
_IMPORTS_BRIDGE = re.compile(r"frida-(objc|swift|java)-bridge")
_BRIDGE_FILES = (("ObjC", "objc.js"), ("Java", "java.js"), ("Swift", "swift.js"))


def _read_bridge(path):
    if path not in _bridges_cache:
        try:
            with open(path, encoding="utf-8") as f:
                _bridges_cache[path] = f.read()
        except OSError:
            _bridges_cache[path] = None
    return _bridges_cache[path]


def with_bridges(source):
    base = os.environ.get("REA_FRIDA_BRIDGES", _BRIDGES_DEFAULT)
    if not base or source.startswith("\U0001F4E6") or _IMPORTS_BRIDGE.search(source):
        return source
    parts = []
    for name, fn in _BRIDGE_FILES:
        if not re.search(r"\b%s\s*[.\[(]" % name, source):
            continue
        if name == "Swift" and os.environ.get("REA_FRIDA_SWIFT") != "1":
            continue
        code = _read_bridge(os.path.join(base, fn))
        if code is not None:
            parts.append(code)
    return source if not parts else "\n;\n".join(parts) + "\n;\n" + source


def _bool(value):
    return value() if callable(value) else bool(value)


class Bridge:
    def __init__(self):
        self.dm = frida.get_device_manager()
        self.sessions = {}
        self.scripts = {}
        self.next_handle = 0

    def handle(self) -> str:
        self.next_handle += 1
        return "h%d" % self.next_handle

    @staticmethod
    def device_json(d):
        return {"id": d.id, "name": d.name, "type": d.type}

    def device(self, device_id, timeout_ms=1000):
        try:
            return self.dm.get_device(device_id, timeout=max(0, int(timeout_ms)) / 1000.0)
        except Exception as exc:  # noqa: BLE001
            text = str(exc)
            if "not found" in text.lower() or isinstance(exc, getattr(frida, "InvalidArgumentError", ())):
                raise LookupError("Device not found") from exc
            raise

    # ---- device manager ----------------------------------------------
    def op_enumerate_devices(self, a):
        return [self.device_json(d) for d in self.dm.enumerate_devices()]

    def op_get_device(self, a):
        return self.device_json(self.device(a["id"], a.get("timeout", 1000)))

    def op_add_remote_device(self, a):
        kwargs = {}
        for src, dst in (("certificate", "certificate"), ("origin", "origin"), ("token", "token"),
                         ("keepaliveInterval", "keepalive_interval")):
            if a.get(src) is not None:
                kwargs[dst] = a[src]
        return self.device_json(self.dm.add_remote_device(a["address"], **kwargs))

    def op_remove_remote_device(self, a):
        self.dm.remove_remote_device(a["address"])
        return None

    # ---- device ------------------------------------------------------
    def op_enumerate_processes(self, a):
        return [{"pid": p.pid, "name": p.name} for p in self.device(a["device"]).enumerate_processes()]

    def op_get_process(self, a):
        pid = int(a["pid"])
        for p in self.device(a["device"]).enumerate_processes():
            if p.pid == pid:
                return {"pid": p.pid, "name": p.name}
        raise LookupError("Process not found")

    def op_spawn(self, a):
        opts = a.get("options") or {}
        kwargs = {}
        for key in ("argv", "env", "envp", "cwd", "stdio"):
            if opts.get(key) is not None:
                kwargs[key] = opts[key]
        return self.device(a["device"]).spawn(a["program"], **kwargs)

    def op_resume(self, a):
        self.device(a["device"]).resume(int(a["pid"]))
        return None

    def op_attach(self, a):
        session = self.device(a["device"]).attach(int(a["pid"]))
        h = self.handle()
        self.sessions[h] = session

        def on_detached(reason=None, crash=None):
            emit({"event": "detached", "session": h, "reason": str(reason)})

        session.on("detached", on_detached)
        return {"handle": h, "pid": int(a["pid"]), "detached": _bool(getattr(session, "is_detached", False))}

    # ---- session -----------------------------------------------------
    def op_session_is_detached(self, a):
        return _bool(getattr(self.sessions[a["session"]], "is_detached", False))

    def op_create_script(self, a):
        session = self.sessions[a["session"]]
        kwargs = {"name": a["name"]} if a.get("name") else {}
        script = session.create_script(with_bridges(a["source"]), **kwargs)
        h = self.handle()
        self.scripts[h] = script

        def on_message(message, data):
            emit({"event": "message", "script": h, "message": message,
                  "data": None if data is None else base64.b64encode(bytes(data)).decode()})

        script.on("message", on_message)
        return {"handle": h}

    def op_detach(self, a):
        session = self.sessions.pop(a["session"], None)
        if session is not None:
            session.detach()
        return None

    # ---- script ------------------------------------------------------
    def op_script_load(self, a):
        self.scripts[a["script"]].load()
        return None

    def op_script_unload(self, a):
        script = self.scripts.pop(a["script"], None)
        if script is not None:
            script.unload()
        return None

    def op_script_is_destroyed(self, a):
        script = self.scripts.get(a["script"])
        return True if script is None else _bool(getattr(script, "is_destroyed", False))


def main():
    bridge = Bridge()
    emit({"event": "ready", "frida": getattr(frida, "__version__", "unknown")})
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            continue
        rid = req.get("id")
        try:
            fn = getattr(bridge, "op_" + str(req.get("op")))
            emit({"id": rid, "result": fn(req.get("args") or {})})
        except Exception as exc:  # noqa: BLE001
            emit({"id": rid, "error": {"type": type(exc).__name__, "message": str(exc) or type(exc).__name__}})


if __name__ == "__main__":
    main()
