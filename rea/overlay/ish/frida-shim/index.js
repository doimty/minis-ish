// SPDX-License-Identifier: MIT
// Copyright (c) 2026 doimty
//
// `frida` module shim for rea-ish. REA's Frida tools import the npm `frida`
// package (Frida 17, glibc prebuilds). On Minis' ish (Alpine musl aarch64)
// there is no Node binding, and the phone runs frida-server 17.32.1, so this
// shim implements the subset of the frida-node API REA uses on top of the
// frida 17.32.1 *Python* bindings through a JSON-lines child process.
//
// Environment:
//   REA_FRIDA_PYTHON        python executable (default: python3)
//   REA_FRIDA_REMOTE        host:port of a frida-server (e.g. 192.168.1.20:27042);
//                           registered as a remote device on first use
//   REA_FRIDA_LOCAL_ALIAS   "remote" (default when REA_FRIDA_REMOTE is set) makes
//                           device id "local" (REA's default) select that remote
//                           device; "local" keeps Frida's real local device
//   REA_FRIDA_BRIDGE_TIMEOUT_MS  per-request ceiling (default 120000)
"use strict";

const { spawn } = require("node:child_process");
const path = require("node:path");

const BRIDGE = path.join(__dirname, "frida_bridge.py");
const REQUEST_TIMEOUT_MS = Number(process.env.REA_FRIDA_BRIDGE_TIMEOUT_MS || 120000);

class Signal {
  constructor() {
    this._handlers = new Set();
  }
  connect(handler) {
    this._handlers.add(handler);
  }
  disconnect(handler) {
    this._handlers.delete(handler);
  }
  _emit(...args) {
    for (const handler of [...this._handlers]) {
      try {
        handler(...args);
      } catch (cause) {
        process.emitWarning(`frida shim signal handler failed: ${cause}`);
      }
    }
  }
}

const bridgeError = (error) => {
  const failure = new Error(error?.message ?? "frida bridge failure");
  failure.name = error?.type ?? "Error";
  return failure;
};

class Bridge {
  constructor() {
    this._next = 0;
    this._pending = new Map();
    this._scripts = new Map();
    this._sessions = new Map();
    this._ready = undefined;
    this._child = undefined;
    this._fatal = undefined;
  }

  start() {
    if (this._ready !== undefined) return this._ready;
    this._ready = new Promise((resolve, reject) => {
      const python = process.env.REA_FRIDA_PYTHON || "python3";
      let child;
      try {
        child = spawn(python, [BRIDGE], { stdio: ["pipe", "pipe", "pipe"] });
      } catch (cause) {
        reject(cause);
        return;
      }
      this._child = child;
      this._starting = true;
      let buffer = "";
      let stderr = "";
      child.stderr.on("data", (chunk) => {
        stderr = (stderr + chunk).slice(-4000);
      });
      child.stdout.setEncoding("utf8");
      child.stdout.on("data", (chunk) => {
        buffer += chunk;
        let index;
        while ((index = buffer.indexOf("\n")) >= 0) {
          const line = buffer.slice(0, index);
          buffer = buffer.slice(index + 1);
          if (!line.trim()) continue;
          let message;
          try {
            message = JSON.parse(line);
          } catch {
            continue;
          }
          if (message.event === "ready") {
            this.fridaVersion = message.frida;
            this._starting = false;
            this._updateRef();
            resolve(this);
          } else if (message.event === "fatal") {
            this._fatal = bridgeError(message.error);
            this._starting = false;
            reject(this._fatal);
          } else if (message.event === "message") {
            const script = this._scripts.get(message.script);
            if (script !== undefined)
              script.message._emit(
                message.message,
                message.data == null ? null : Buffer.from(message.data, "base64"),
              );
          } else if (message.event === "detached") {
            const session = this._sessions.get(message.session);
            if (session !== undefined) session._markDetached(message.reason);
          } else if (message.id !== undefined && this._pending.has(message.id)) {
            const { resolve: done, reject: fail, timer } = this._pending.get(message.id);
            clearTimeout(timer);
            this._pending.delete(message.id);
            this._updateRef();
            if (message.error !== undefined) fail(bridgeError(message.error));
            else done(message.result);
          }
        }
      });
      child.on("error", (cause) => {
        this._fatal = cause;
        reject(cause);
        this._failAll(cause);
      });
      child.on("exit", (code) => {
        this._starting = false;
        const cause =
          this._fatal ??
          new Error(`frida bridge exited with code ${code}${stderr ? `: ${stderr.trim()}` : ""}`);
        reject(cause);
        this._failAll(cause);
        for (const session of this._sessions.values()) session._markDetached("process-terminated");
        this._ready = undefined;
        this._child = undefined;
      });
      // The bridge keeps the event loop alive only while a request is pending.
      this._updateRef();
    });
    return this._ready;
  }

  _updateRef() {
    const child = this._child;
    if (child === undefined) return;
    const method =
      this._pending.size > 0 || this._starting || this._sessions.size > 0 ? "ref" : "unref";
    for (const handle of [child, child.stdout, child.stderr, child.stdin]) handle?.[method]?.();
  }

  _failAll(cause) {
    for (const { reject, timer } of this._pending.values()) {
      clearTimeout(timer);
      reject(cause);
    }
    this._pending.clear();
  }

  async call(op, args = {}) {
    await this.start();
    return new Promise((resolve, reject) => {
      const id = ++this._next;
      const timer = setTimeout(() => {
        this._pending.delete(id);
        this._updateRef();
        reject(new Error(`frida bridge request ${op} timed out after ${REQUEST_TIMEOUT_MS} ms`));
      }, REQUEST_TIMEOUT_MS);
      timer.unref?.();
      this._pending.set(id, { resolve, reject, timer });
      this._updateRef();
      this._child.stdin.write(JSON.stringify({ id, op, args }) + "\n");
    });
  }
}

class Script {
  constructor(bridge, handle) {
    this._bridge = bridge;
    this._handle = handle;
    this._destroyed = false;
    this.message = new Signal();
    this.destroyed = new Signal();
    bridge._scripts.set(handle, this);
  }
  get isDestroyed() {
    return this._destroyed;
  }
  async load() {
    await this._bridge.call("script_load", { script: this._handle });
  }
  async unload() {
    try {
      await this._bridge.call("script_unload", { script: this._handle });
    } finally {
      this._markDestroyed();
    }
  }
  _markDestroyed() {
    if (this._destroyed) return;
    this._destroyed = true;
    this._bridge._scripts.delete(this._handle);
    this.destroyed._emit();
  }
}

class Session {
  constructor(bridge, handle, pid, detached) {
    this._bridge = bridge;
    this._handle = handle;
    this.pid = pid;
    this._detached = Boolean(detached);
    this._scripts = new Set();
    this.detached = new Signal();
    bridge._sessions.set(handle, this);
    bridge._updateRef();
  }
  isDetached() {
    return this._detached;
  }
  _markDetached(reason) {
    if (this._detached) return;
    this._detached = true;
    for (const script of this._scripts) script._markDestroyed();
    this._bridge._sessions.delete(this._handle);
    this._bridge._updateRef();
    this.detached._emit(reason);
  }
  async createScript(source, options = {}) {
    const result = await this._bridge.call("create_script", {
      session: this._handle,
      source,
      name: options.name,
    });
    const script = new Script(this._bridge, result.handle);
    this._scripts.add(script);
    return script;
  }
  async detach() {
    try {
      await this._bridge.call("detach", { session: this._handle });
    } finally {
      this._markDetached("application-requested");
    }
  }
}

class Process {
  constructor(row) {
    this.pid = row.pid;
    this.name = row.name;
    this.parameters = {};
  }
}

class Device {
  constructor(bridge, row) {
    this._bridge = bridge;
    this.id = row.id;
    this.name = row.name;
    this.type = row.type;
  }
  async enumerateProcesses() {
    const rows = await this._bridge.call("enumerate_processes", { device: this.id });
    return rows.map((row) => new Process(row));
  }
  async getProcessByPid(pid) {
    return new Process(await this._bridge.call("get_process", { device: this.id, pid }));
  }
  async spawn(program, options = {}) {
    return this._bridge.call("spawn", { device: this.id, program, options });
  }
  async resume(pid) {
    await this._bridge.call("resume", { device: this.id, pid });
  }
  async attach(pid) {
    const result = await this._bridge.call("attach", { device: this.id, pid });
    return new Session(this._bridge, result.handle, result.pid, result.detached);
  }
}

class DeviceManager {
  constructor(bridge) {
    this._bridge = bridge;
    this._defaultRemote = undefined;
    this.added = new Signal();
    this.removed = new Signal();
    this.changed = new Signal();
  }
  async _ensureDefaultRemote() {
    const address = process.env.REA_FRIDA_REMOTE;
    if (!address) return undefined;
    if (this._defaultRemote === undefined)
      this._defaultRemote = this._bridge
        .call("add_remote_device", { address })
        .then((row) => new Device(this._bridge, row))
        .catch((cause) => {
          this._defaultRemote = undefined;
          throw cause;
        });
    return this._defaultRemote;
  }
  _aliasLocal() {
    const alias = process.env.REA_FRIDA_LOCAL_ALIAS || (process.env.REA_FRIDA_REMOTE ? "remote" : "local");
    return alias === "remote";
  }
  async enumerateDevices() {
    await this._ensureDefaultRemote();
    const rows = await this._bridge.call("enumerate_devices");
    return rows.map((row) => new Device(this._bridge, row));
  }
  async getDeviceById(id, timeout = 1000) {
    if (id === "local" && this._aliasLocal()) {
      const remote = await this._ensureDefaultRemote();
      if (remote !== undefined) return remote;
    } else {
      await this._ensureDefaultRemote().catch(() => undefined);
    }
    return new Device(this._bridge, await this._bridge.call("get_device", { id, timeout }));
  }
  async addRemoteDevice(address, options = {}) {
    return new Device(
      this._bridge,
      await this._bridge.call("add_remote_device", { address, ...options }),
    );
  }
  async removeRemoteDevice(address) {
    if (process.env.REA_FRIDA_REMOTE === address) this._defaultRemote = undefined;
    await this._bridge.call("remove_remote_device", { address });
  }
}

let sharedManager;
const getDeviceManager = () => {
  if (sharedManager === undefined) sharedManager = new DeviceManager(new Bridge());
  return sharedManager;
};

module.exports = {
  getDeviceManager,
  DeviceManager,
  Device,
  Session,
  Script,
  Process,
  Signal,
  // Exposed for diagnostics and offline tests.
  _Bridge: Bridge,
  _bridgePath: BRIDGE,
};
