# SPDX-License-Identifier: MIT
"""Offline stand-in for the frida 17.32.1 Python API used by rea-ish's frida
shim tests (no device, no frida-core). Behaviour mirrors the real bindings'
call shapes: DeviceManager.get_device/add_remote_device, Device.spawn/attach,
Session.create_script/detach and Script.on("message")."""
import threading

__version__ = "17.32.1-fake"


class InvalidArgumentError(Exception):
    pass


class ProcessNotFoundError(Exception):
    pass


class _Process:
    def __init__(self, pid, name):
        self.pid = pid
        self.name = name


class _Script:
    def __init__(self, session, source, name):
        self.session = session
        self.source = source
        self.name = name
        self._handlers = []
        self._destroyed = False

    def on(self, signal, handler):
        if signal == "message":
            self._handlers.append(handler)

    def load(self):
        # emulate `send({hello: ...})` and a binary payload from the agent
        def fire():
            for h in self._handlers:
                h({"type": "send", "payload": {"hello": self.name or "script", "pid": self.session.pid}}, b"\x01\x02")
        threading.Timer(0.05, fire).start()

    def unload(self):
        self._destroyed = True

    def is_destroyed(self):
        return self._destroyed


class _Session:
    def __init__(self, pid):
        self.pid = pid
        self._detached = False
        self._handlers = []

    def on(self, signal, handler):
        if signal == "detached":
            self._handlers.append(handler)

    def is_detached(self):
        return self._detached

    def create_script(self, source, name=None):
        return _Script(self, source, name)

    def detach(self):
        self._detached = True
        for h in self._handlers:
            h("application-requested", None)


class _Device:
    def __init__(self, id, name, type):
        self.id = id
        self.name = name
        self.type = type
        self._procs = [_Process(1, "launchd"), _Process(4242, "SpringBoard")]

    def enumerate_processes(self):
        return list(self._procs)

    def spawn(self, program, argv=None, envp=None, env=None, cwd=None, stdio=None):
        pid = 5000 + len(self._procs)
        self._procs.append(_Process(pid, program if isinstance(program, str) else program[0]))
        return pid

    def resume(self, pid):
        return None

    def attach(self, pid):
        if pid not in [p.pid for p in self._procs]:
            raise ProcessNotFoundError("unable to find process with pid %d" % pid)
        return _Session(pid)


class _DeviceManager:
    def __init__(self):
        self._devices = [_Device("local", "Local System", "local")]

    def enumerate_devices(self):
        return list(self._devices)

    def get_device(self, id, timeout=0):
        for d in self._devices:
            if d.id == id:
                return d
        raise InvalidArgumentError("device not found")

    def add_remote_device(self, address, certificate=None, origin=None, token=None, keepalive_interval=None):
        did = "socket@" + address
        for d in self._devices:
            if d.id == did:
                return d
        d = _Device(did, address, "remote")
        self._devices.append(d)
        return d

    def remove_remote_device(self, address):
        self._devices = [d for d in self._devices if d.id != "socket@" + address]


_manager = _DeviceManager()


def get_device_manager():
    return _manager
