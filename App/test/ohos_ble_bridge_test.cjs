// Run with node --test App/test/ohos_ble_bridge_test.cjs.
// Execute the actual bridge with the DevEco TypeScript compiler and fake radio.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const studio = process.env.CHIRP_DEVECO_HOME ?? 'C:/Program Files/Huawei/DevEco Studio';
const ts = require(require.resolve('typescript', {paths: [__dirname, path.join(studio, 'tools/ohpm')]}));
const source = path.join(__dirname, '../ohos/entry/src/main/ets/entryability/OhosBleBridge.ets');
const compiled = ts.transpileModule(fs.readFileSync(source, 'utf8'), {
  compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020},
}).outputText;

const original = '10:00:00:00:00:01';
const neighbor = '10:00:00:00:00:02';
const replacement = '10:00:00:00:00:03';
const identity = '0b'.repeat(16);
const other = '16'.repeat(16);
const flush = () => new Promise(resolve => setImmediate(resolve));

function boot(files = new Map(), requestPermissionsFromUser) {
  const scanners = [];
  class Channel {
    setMethodCallHandler() {}
    setStreamHandler() {}
  }
  class Scanner {
    on(_, callback) { this.report = callback; }
    off() {}
    async startScan() {}
    async stopScan() {}
  }
  const api = {
    '@kit.AbilityKit': {
      abilityAccessCtrl: {
        GrantStatus: {PERMISSION_GRANTED: 0},
        createAtManager: () => ({requestPermissionsFromUser}),
      },
    },
    '@kit.ArkTS': {util: {TextDecoder: {create: () => new TextDecoder()}}},
    '@kit.BasicServicesKit': {deviceInfo: {sdkApiVersion: 26}},
    '@kit.ConnectivityKit': {
      access: {
        on() {}, off() {}, getState: () => 1, BluetoothState: {STATE_ON: 1},
        isValidRandomDeviceId: () => false,
      },
      ble: {
        createBleScanner: () => {
          const scanner = new Scanner();
          scanners.push(scanner);
          return scanner;
        },
        ScanDuty: {SCAN_MODE_LOW_LATENCY: 1}, MatchMode: {MATCH_MODE_AGGRESSIVE: 1},
      },
    },
    '@kit.CoreFileKit': {
      fileIo: {accessSync: key => files.has(key), unlinkSync: key => files.delete(key)},
    },
    '@kit.CryptoArchitectureKit': {},
    '@ohos/flutter_ohos': {MethodChannel: Channel, EventChannel: Channel},
  };
  const exported = {};
  vm.runInNewContext(compiled, {
    exports: exported, require: name => api[name], clearTimeout,
    setTimeout: (callback, delay) => setTimeout(callback, delay / 100),
    console: {warn() {}},
  });
  const bridge = new exported.OhosBleBridge({filesDir: '/test'}, {});
  bridge.readFileBytes = key => files.get(key) ?? null;
  bridge.writeAtomic = (key, value) => files.set(key, value.slice());
  bridge.hasBluetoothPermission = () => true;
  bridge.connectGatt = () => bridge.finish(7);
  const call = (method, args) => new Promise((resolve, reject) => {
    bridge.onMethodCall({method, args}, {
      success: resolve,
      error: code => reject(new Error(code)),
      notImplemented: () => reject(new Error('not implemented')),
    });
  });
  const select = address => Object.assign(bridge, {
    ready: true, connectedAddress: address, connectedDeviceId: address,
  });
  return {bridge, call, select, scanners};
}

test('recording requests Bluetooth access without using the radio', async () => {
  let requests = 0;
  const {bridge, call, scanners} = boot(new Map(), async (_, permissions) => {
    assert.deepEqual([...permissions], ['ohos.permission.ACCESS_BLUETOOTH']);
    requests++;
    return {authResults: [requests === 1 ? -1 : 0]};
  });
  bridge.hasBluetoothPermission = () => false;
  await assert.rejects(call('requestBluetoothPermission'), /permissionDenied/);
  await call('requestBluetoothPermission');
  bridge.hasBluetoothPermission = () => true;
  await call('requestBluetoothPermission');
  assert.equal(requests, 2);
  assert.equal(scanners.length, 0);
  bridge.close();
});

test('startup with revoked permission skips the permission dialog and scan', async () => {
  const {bridge, call, scanners} = boot();
  bridge.hasBluetoothPermission = () => false;
  await assert.rejects(call('restoreConnection', original), /permissionDenied/);
  assert.equal(bridge.requestingPermission, false);
  assert.equal(scanners.length, 0);
  bridge.close();
});

test('lost acknowledgement survives another attempt, a rejection and a restart', async () => {
  const files = new Map();
  const a = boot(files);
  a.select(original);
  assert.equal(await a.call('stagePairing', identity), original);
  a.bridge.close();
  const b = boot(files);
  b.select(neighbor);
  await b.call('stagePairing', other);
  b.select(replacement);
  assert.equal(await b.call('pendingPairing', identity), original);
  b.select(neighbor);
  await b.call('discardPairing', other);
  assert.equal(await b.call('pendingPairing', other), null);
  b.bridge.close();
  const c = boot(files);
  c.select(replacement);
  assert.equal(await c.call('pendingPairing', identity), original);
  await c.call('commitPairing', [original, identity]);
  assert.equal(await c.call('boundAddress'), original);
  assert.equal(files.size, 1);
  c.select(neighbor);
  assert.equal(await c.call('stagePairing', identity), original);
  await c.call('commitPairing', [original, identity]);
  assert.equal(c.bridge.readPeerMapping(original).deviceId, neighbor);
  c.select(original);
  await assert.rejects(c.call('stagePairing', other), /identityUnverified/);
  assert.equal(await c.call('bindingIdentity', original), identity);
  assert.equal(files.size, 1);
  c.bridge.close();
});

test('a rejected legacy code can be retried without a persistent alias', async () => {
  const files = new Map();
  const {bridge, call, select} = boot(files);
  select(original);
  await call('stagePairing', null);
  await call('discardPairing', null);
  assert.equal(files.size, 0);
  assert.equal(await call('stagePairing', null), original);
  await call('commitPairing', [original, null]);
  assert.equal(files.size, 1);
  assert.equal(await call('boundAddress'), original);
  bridge.close();
});

for (const failure of ['hung', 'throws', 'rejects']) {
  test('retry stop on the same scanner after stopScan ' + failure, async () => {
    const {bridge, call, scanners} = boot();
    const passive = assert.rejects(call('scan'), /stopFailed/);
    await flush();
    const old = scanners[0];
    let attempts = 0;
    let complete;
    const blocked = new Promise(resolve => { complete = resolve; });
    old.stopScan = () => {
      attempts++;
      if (attempts === 3) return Promise.resolve();
      if (failure === 'hung') return blocked;
      if (failure === 'throws') throw new Error('radio busy');
      return Promise.reject(new Error('radio busy'));
    };
    await assert.rejects(call('connectNearby', replacement), /stopFailed/);
    await passive;
    await assert.rejects(call('connectNearby', replacement), /stopFailed/);
    assert.equal(attempts, 2);
    assert.equal(scanners.length, 1);
    const next = call('connectNearby', replacement);
    await flush();
    assert.equal(attempts, 3);
    assert.equal(scanners.length, 2);
    complete();
    await flush();
    old.report({scanResult: [{deviceId: replacement}]});
    assert.equal(bridge.scanner, scanners[1]);
    scanners[1].report({scanResult: [{deviceId: replacement}]});
    assert.equal(await next, 7);
    bridge.close();
  });
}
