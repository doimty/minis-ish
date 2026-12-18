#!/usr/bin/env node
// SPDX-License-Identifier: MIT
// Offline test of the rea-ish `frida` shim. Uses tests/fake_frida (a stand-in
// for the frida 17.32.1 Python API) unless REA_FRIDA_TEST_REAL=1, in which case
// the installed `frida` Python module is only imported (no device needed).
//
// usage: node frida-shim.test.mjs <path-to-frida-shim-dir>
import { createRequire } from "node:module";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import assert from "node:assert/strict";

const here = dirname(fileURLToPath(import.meta.url));
const shimDir = resolve(process.argv[2] ?? join(here, "..", "frida-shim"));
const require = createRequire(import.meta.url);
const results = [];
const step = async (name, fn) => {
  try {
    await fn();
    results.push([name, true]);
    console.log(`[PASS] ${name}`);
  } catch (cause) {
    results.push([name, false]);
    console.log(`[FAIL] ${name}: ${cause?.stack ?? cause}`);
  }
};

if (process.env.REA_FRIDA_TEST_REAL === "1") {
  const frida = require(shimDir);
  const bridge = new frida._Bridge();
  await step("real frida python module imports through the bridge", async () => {
    await bridge.start();
    assert.match(String(bridge.fridaVersion), /^17\.32\.1/);
  });
  await step("real frida enumerates the local device", async () => {
    const devices = await bridge.call("enumerate_devices");
    assert.ok(devices.some((d) => d.type === "local"));
  });
  bridge._child?.kill();
} else {
  process.env.PYTHONPATH = [join(here, "fake_frida"), process.env.PYTHONPATH].filter(Boolean).join(":");
  process.env.REA_FRIDA_REMOTE = "127.0.0.1:27042";
  delete process.env.REA_FRIDA_LOCAL_ALIAS;
  const frida = require(shimDir);
  const manager = frida.getDeviceManager();
  let device;
  await step("enumerateDevices registers REA_FRIDA_REMOTE", async () => {
    const devices = await manager.enumerateDevices();
    const ids = devices.map((d) => d.id);
    assert.deepEqual(ids, ["local", "socket@127.0.0.1:27042"]);
    assert.equal(devices[1].type, "remote");
  });
  await step('getDeviceById("local") aliases the remote device', async () => {
    device = await manager.getDeviceById("local", 1000);
    assert.equal(device.id, "socket@127.0.0.1:27042");
  });
  await step('unknown device raises "Device not found" (REA lookup-timeout contract)', async () => {
    await assert.rejects(manager.getDeviceById("usb-nope", 1000), (e) => e.message === "Device not found");
  });
  await step("addRemoteDevice/removeRemoteDevice", async () => {
    const d = await manager.addRemoteDevice("10.0.0.2:1234", { token: "t" });
    assert.equal(d.id, "socket@10.0.0.2:1234");
    await manager.removeRemoteDevice("10.0.0.2:1234");
    const ids = (await manager.enumerateDevices()).map((x) => x.id);
    assert.ok(!ids.includes("socket@10.0.0.2:1234"));
  });
  await step("enumerateProcesses/getProcessByPid", async () => {
    const procs = await device.enumerateProcesses();
    assert.ok(procs.some((p) => p.name === "SpringBoard"));
    const p = await device.getProcessByPid(4242);
    assert.equal(p.name, "SpringBoard");
    await assert.rejects(device.getProcessByPid(99999));
  });
  await step("spawn/resume/attach/script messages/unload/detach", async () => {
    const pid = await device.spawn("com.example.app", { argv: ["com.example.app"] });
    assert.ok(pid > 5000);
    await device.resume(pid);
    const session = await device.attach(pid);
    assert.equal(session.pid, pid);
    assert.equal(session.isDetached(), false);
    const script = await session.createScript("send({hello:1})", { name: "probe" });
    const message = new Promise((resolve) => script.message.connect((m, data) => resolve([m, data])));
    await script.load();
    const [m, data] = await message;
    assert.equal(m.type, "send");
    assert.deepEqual(m.payload, { hello: "probe", pid });
    assert.ok(Buffer.isBuffer(data) && data.equals(Buffer.from([1, 2])));
    assert.equal(script.isDestroyed, false);
    await script.unload();
    assert.equal(script.isDestroyed, true);
    let detachedReason;
    session.detached.connect((reason) => (detachedReason = reason));
    await session.detach();
    assert.equal(session.isDetached(), true);
    assert.equal(detachedReason, "application-requested");
  });
  await step("attach to a missing pid surfaces the Python error type", async () => {
    await assert.rejects(device.attach(31337), (e) => e.name === "ProcessNotFoundError");
  });
}

const failed = results.filter(([, ok]) => !ok).length;
console.log(`frida shim: ${results.length - failed} passed, ${failed} failed`);
process.exit(failed === 0 ? 0 : 1);
