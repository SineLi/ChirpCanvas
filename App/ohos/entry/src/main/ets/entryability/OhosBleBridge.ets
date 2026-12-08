import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { access, ble, common as bluetoothCommon, constant } from '@kit.ConnectivityKit';
import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import {
  Any,
  BinaryMessenger,
  EventChannel,
  EventSink,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  StreamHandler
} from '@ohos/flutter_ohos';

const BLUETOOTH_PERMISSION: Permissions = 'ohos.permission.ACCESS_BLUETOOTH';
const PERSISTENT_MAC_PERMISSION: Permissions = 'ohos.permission.PERSISTENT_BLUETOOTH_PEERS_MAC';
const SERVICE_UUID = '0000FFF0-0000-1000-8000-00805F9B34FB';
const NOTIFY_UUID = '0000FFF1-0000-1000-8000-00805F9B34FB';
const WRITE_UUID = '0000FFF2-0000-1000-8000-00805F9B34FB';
const DEFAULT_ATT_PAYLOAD = 20;
const MAX_FRAME_BYTES = 1032;
const PERMISSION_DENIED_CODE = 201;
const INVALID_PARAMETER_CODE = 401;
const CAPABILITY_NOT_SUPPORTED_CODE = 801;
const BLUETOOTH_DISABLED_CODE = 2900003;
const REAL_ADDRESS_FILTER_MIN_API = 23;
const MAC_ADDRESS_RE = /^([0-9A-F]{2}:){5}[0-9A-F]{2}$/;
const UTF8_DECODER = util.TextDecoder.create('utf-8', { ignoreBOM: true });

export class OhosBleBridge implements MethodCallHandler, StreamHandler {
  private readonly context: common.UIAbilityContext;
  private readonly methods: MethodChannel;
  private readonly eventChannel: EventChannel;
  private readonly ownerPath: string;
  private readonly addressPath: string;
  private readonly peerPath: string;
  private events?: EventSink;
  private pending?: MethodResult;
  private deadline?: number;
  private requestingPermission = false;
  private permissionResult?: MethodResult;
  private scanner?: ble.BleScanner;
  private scanCallback?: (report: ble.ScanReport) => void;
  private finishDiscovery?: () => void;
  private gatt?: ble.GattClientDevice;
  private connectedAddress?: string;
  private connectedDeviceId?: string;
  private connectedRawDeviceId?: string;
  private readonly seenScanDevices = new Set<string>();
  private connectionCallback?: (state: ble.BLEConnectionChangeState) => void;
  private characteristicCallback?: (characteristic: ble.BLECharacteristic) => void;
  private input?: ble.BLECharacteristic;
  private output?: ble.BLECharacteristic;
  private discovering = false;
  private ready = false;
  private linkId = 0;
  private writeSession = 0;
  private closed = false;

  constructor(context: common.UIAbilityContext, messenger: BinaryMessenger) {
    this.context = context;
    this.ownerPath = `${context.filesDir}/ble_owner`;
    this.addressPath = `${context.filesDir}/ble_address`;
    this.peerPath = `${context.filesDir}/ble_peer`;
    this.methods = new MethodChannel(messenger, 'chirpcanvas/ohos_ble');
    this.eventChannel = new EventChannel(messenger, 'chirpcanvas/ohos_ble_events');
    this.methods.setMethodCallHandler(this);
    this.eventChannel.setStreamHandler(this);
  }

  onListen(_args: Any, events: EventSink): void {
    if (!this.closed) {
      this.events = events;
    }
  }

  onCancel(_args: Any): void {
    this.events = undefined;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (this.closed) {
      result.error('disconnected', '', null);
      return;
    }
    try {
      switch (call.method) {
        case 'owner':
          result.success(this.loadOrCreateOwner());
          break;
        case 'boundAddress':
          result.success(this.readSavedAddress());
          break;
        case 'rememberAddress': {
          const address = normalizeAddress(call.args);
          if (address === null) {
            result.error('badAddress', '', null);
          } else {
            this.rememberAddress(address, result);
          }
          break;
        }
        case 'disconnect':
          this.failLink('disconnected');
          result.success(null);
          break;
        case 'scan':
        case 'connect':
        case 'write':
          this.handleRadioCall(call, result);
          break;
        default:
          result.notImplemented();
          break;
      }
    } catch (error) {
      const code = (error as BusinessError).code;
      if (code === PERMISSION_DENIED_CODE) {
        if (this.pending === result) {
          this.failLink('permissionDenied');
        } else {
          result.error('permissionDenied', '', null);
        }
      } else {
        result.error('storageUnavailable', '', null);
      }
    }
  }

  private handleRadioCall(call: MethodCall, result: MethodResult): void {
    // A pairing sheet can restart passive discovery while the already-bound
    // link is sending configuration. Prioritize active GATT operations.
    if (call.method !== 'scan' && this.finishDiscovery) {
      this.finishDiscovery();
    }
    if (this.pending || this.requestingPermission) {
      result.error('busy', '', null);
      return;
    }
    if (this.hasBluetoothPermission()) {
      this.radio(call, result);
      return;
    }
    if (call.method === 'write') {
      result.error('permissionDenied', '', null);
      return;
    }
    this.requestingPermission = true;
    this.permissionResult = result;
    abilityAccessCtrl.createAtManager()
      .requestPermissionsFromUser(this.context, [BLUETOOTH_PERMISSION])
      .then((response) => {
        if (this.permissionResult !== result) {
          return;
        }
        this.requestingPermission = false;
        this.permissionResult = undefined;
        if (this.closed) {
          result.error('disconnected', '', null);
          return;
        }
        if (response.authResults.length > 0 &&
          response.authResults[0] === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
          this.radio(call, result);
        } else {
          result.error('permissionDenied', '', null);
        }
      })
      .catch(() => {
        if (this.permissionResult !== result) {
          return;
        }
        this.requestingPermission = false;
        this.permissionResult = undefined;
        result.error('permissionDenied', '', null);
      });
  }

  private hasBluetoothPermission(): boolean {
    return this.hasPermission(BLUETOOTH_PERMISSION);
  }

  private hasPermission(permission: Permissions): boolean {
    try {
      const bundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION
      );
      const tokenId = bundleInfo.appInfo.accessTokenId;
      return abilityAccessCtrl.createAtManager().checkAccessTokenSync(
        tokenId,
        permission
      ) === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (_) {
      return false;
    }
  }

  private async rememberAddress(address: string, result: MethodResult): Promise<void> {
    try {
      const previousAddress = this.readSavedAddress();
      const previousPeer = this.readSavedPeerId();
      const peerId = this.connectedAddress === address && this.connectedDeviceId !== undefined
        ? this.connectedDeviceId
        : address;
      const rawPeerId = this.connectedAddress === address && this.connectedRawDeviceId !== undefined
        ? this.connectedRawDeviceId
        : peerId;
      this.writeAtomic(this.addressPath, encodeAscii(address));
      if (peerId !== address) {
        this.writeAtomic(this.peerPath, encodeAscii(`${address}\n${peerId}`));
      } else {
        this.removeFileIfExists(this.peerPath);
      }
      await this.persistPeerDeviceId(peerId, rawPeerId, previousPeer ?? previousAddress);
      if (this.closed) {
        result.error('disconnected', '', null);
        return;
      }
      result.success(null);
    } catch (_) {
      if (!this.closed) {
        result.error('storageUnavailable', '', null);
      }
    }
  }

  private async persistPeerDeviceId(
    peerId: string,
    rawPeerId: string,
    previousPeerId: string | null
  ): Promise<void> {
    if (!this.hasPermission(BLUETOOTH_PERMISSION) ||
      !this.hasPermission(PERSISTENT_MAC_PERMISSION) ||
      !this.isBluetoothEnabled()) {
      return;
    }
    let existing = new Map<string, string>();
    try {
      for (const id of access.getPersistentDeviceIds()) {
        const normalized = normalizeAddress(id);
        if (normalized !== null) {
          existing.set(normalized, id);
        }
      }
    } catch (_) {
      existing = new Map<string, string>();
    }
    if (previousPeerId !== null && previousPeerId !== peerId) {
      const stale = existing.get(previousPeerId);
      if (stale !== undefined) {
        try {
          await access.deletePersistentDeviceId(stale);
        } catch (_) {
          // Best-effort cleanup of the previous persistent virtual MAC.
        }
      }
    }
    if (!existing.has(peerId)) {
      try {
        await access.addPersistentDeviceId(rawPeerId);
      } catch (_) {
        // Ignore if the system does not recognize peerId as a random device ID
        // or the profile was signed without ACL in a local debug build.
      }
    }
  }

  private isValidRandomDeviceId(address: string): boolean {
    try {
      return access.isValidRandomDeviceId(address);
    } catch (_) {
      return false;
    }
  }

  private isBluetoothEnabled(): boolean {
    try {
      const state = access.getState();
      return state === access.BluetoothState.STATE_ON ||
        state === access.BluetoothState.STATE_BLE_ON;
    } catch (_) {
      return false;
    }
  }

  private radio(call: MethodCall, result: MethodResult): void {
    if (!this.isBluetoothEnabled()) {
      result.error('bluetoothOff', '', null);
      return;
    }
    switch (call.method) {
      case 'scan':
        this.startScan(null, result);
        break;
      case 'connect': {
        const address = normalizeAddress(call.args);
        if (address === null) {
          result.error('badAddress', '', null);
          return;
        }
        this.releaseLink();
        this.startScan(address, result);
        break;
      }
      case 'write': {
        const raw: Any = call.args;
        if (!this.ready || !this.gatt || !this.output || !(raw instanceof Uint8Array)) {
          result.error('writeUnavailable', '', null);
          return;
        }
        const bytes: Uint8Array = raw;
        if (bytes.length === 0 || bytes.length > MAX_FRAME_BYTES) {
          result.error('writeUnavailable', '', null);
          return;
        }
        this.begin(result, 8000, () => this.failLink('writeTimeout'));
        this.writeFrame(bytes);
        break;
      }
      default:
        result.notImplemented();
        break;
    }
  }

  private startScan(
    targetAddress: string | null,
    result: MethodResult,
    useRealAddressFilter = true
  ): void {
    const found = new Map<string, Map<string, string>>();
    let scanner: ble.BleScanner;
    try {
      scanner = ble.createBleScanner();
    } catch (error) {
      result.error(mapBleError(error, 'scanFailed'), '', null);
      return;
    }

    const mappedPeerId = targetAddress === null ? null : this.readMappedPeerId(targetAddress);
    const validMappedPeer = mappedPeerId !== null && this.isValidRandomDeviceId(mappedPeerId)
      ? mappedPeerId
      : null;
    const knownVirtualTarget = targetAddress !== null &&
      (validMappedPeer !== null ||
        this.seenScanDevices.has(targetAddress) ||
        this.isValidRandomDeviceId(targetAddress));
    const filteringByRealAddress = targetAddress !== null &&
      !knownVirtualTarget &&
      useRealAddressFilter &&
      deviceInfo.sdkApiVersion >= REAL_ADDRESS_FILTER_MIN_API;

    const callback = (report: ble.ScanReport): void => {
      if (this.scanner !== scanner || this.scanCallback !== callback) {
        return;
      }
      for (const item of report.scanResult) {
        const deviceId = normalizeAddress(item.deviceId);
        if (deviceId === null) {
          continue;
        }
        const name = resolveDeviceName(item);
        if (name === null || (name !== 'E104-BT5005A' && !name.startsWith('ChirpCanvas'))) {
          continue;
        }
        if (targetAddress === null) {
          this.seenScanDevices.add(deviceId);
          const entry = new Map<string, string>();
          entry.set('address', deviceId);
          entry.set('name', name);
          found.set(deviceId, entry);
        } else {
          const reportedAddress = item.address ? normalizeAddress(item.address.address) : null;
          const matched = filteringByRealAddress ||
            deviceId === targetAddress ||
            (validMappedPeer !== null && deviceId === validMappedPeer) ||
            (reportedAddress !== null && reportedAddress === targetAddress);
          if (matched) {
            this.stopScan();
            this.connectedAddress = targetAddress;
            this.connectedDeviceId = deviceId;
            this.connectedRawDeviceId = item.deviceId.trim();
            this.connectGatt(item.deviceId);
            return;
          }
        }
      }
    };

    if (targetAddress === null) {
      this.finishDiscovery = (): void => {
        this.stopScan();
        this.finish(Array.from(found.values()));
      };
    }

    this.begin(result, targetAddress === null ? 3500 : 8000, () => {
      if (targetAddress === null) {
        this.finishDiscovery?.();
      } else {
        this.stopScan();
        this.finish(undefined, 'notFound');
      }
    });

    this.scanner = scanner;
    this.scanCallback = callback;

    const filters: Array<ble.ScanFilter> = filteringByRealAddress && targetAddress !== null
      ? [
          {
            serviceUuid: SERVICE_UUID,
            deviceId: targetAddress
          },
          {
            serviceUuid: SERVICE_UUID,
            address: {
              address: targetAddress,
              addressType: bluetoothCommon.BluetoothAddressType.REAL,
              rawAddressType: bluetoothCommon.BluetoothRawAddressType.PUBLIC
            }
          },
          {
            serviceUuid: SERVICE_UUID,
            address: {
              address: targetAddress,
              addressType: bluetoothCommon.BluetoothAddressType.REAL,
              rawAddressType: bluetoothCommon.BluetoothRawAddressType.RANDOM
            }
          }
        ]
      : [{ serviceUuid: SERVICE_UUID }];
    const options: ble.ScanOptions = {
      interval: 0,
      dutyMode: ble.ScanDuty.SCAN_MODE_LOW_LATENCY,
      matchMode: ble.MatchMode.MATCH_MODE_AGGRESSIVE
    };
    const handleStartFailure = (error: Object): void => {
      if (this.scanner !== scanner) {
        return;
      }
      const errCode = (error as BusinessError).code;
      if (filteringByRealAddress &&
        (errCode === INVALID_PARAMETER_CODE || errCode === CAPABILITY_NOT_SUPPORTED_CODE)) {
        this.stopScan();
        this.startScan(targetAddress, result, false);
        return;
      }
      const code = mapBleError(error, 'scanFailed');
      if (targetAddress === null) {
        this.stopScan();
        this.finish(undefined, code);
      } else {
        this.failLink(code);
      }
    };
    try {
      scanner.on('BLEDeviceFind', callback);
      scanner.startScan(filters, options).catch((error: BusinessError) => {
        handleStartFailure(error);
      });
    } catch (error) {
      handleStartFailure(error);
    }
  }

  private connectGatt(deviceId: string): void {
    this.schedule(12000, () => this.failLink('connectTimeout'));
    let client: ble.GattClientDevice;
    try {
      client = ble.createGattClientDevice(deviceId);
    } catch (error) {
      this.failLink(mapBleError(error, 'connectFailed'));
      return;
    }

    const onConnectionStateChange = (change: ble.BLEConnectionChangeState): void => {
      if (this.gatt !== client) {
        return;
      }
      if (change.state === constant.ProfileConnectionState.STATE_DISCONNECTED) {
        this.failLink(this.ready ? 'disconnected' : 'connectFailed');
      } else if (change.state === constant.ProfileConnectionState.STATE_CONNECTED) {
        if (this.ready || this.discovering) {
          return;
        }
        this.discovering = true;
        this.discoverAndSubscribe(client);
      }
    };

    const onCharacteristicChange = (characteristic: ble.BLECharacteristic): void => {
      if (this.gatt !== client || !this.ready || !this.input) {
        return;
      }
      if (!sameUuid(characteristic.characteristicUuid, this.input.characteristicUuid)) {
        return;
      }
      const copy = new Uint8Array(characteristic.characteristicValue.slice(0));
      this.events?.success([this.linkId, copy]);
    };

    this.gatt = client;
    this.connectionCallback = onConnectionStateChange;
    this.characteristicCallback = onCharacteristicChange;
    this.discovering = false;
    this.ready = false;

    try {
      client.on('BLEConnectionStateChange', onConnectionStateChange);
      client.on('BLECharacteristicChange', onCharacteristicChange);
      client.connect();
    } catch (error) {
      this.failLink(mapBleError(error, 'connectFailed'));
    }
  }

  private async discoverAndSubscribe(client: ble.GattClientDevice): Promise<void> {
    let services: Array<ble.GattService>;
    try {
      services = await client.getServices();
    } catch (error) {
      if (this.gatt === client) {
        this.failLink(mapBleError(error, 'discoverFailed'));
      }
      return;
    }
    if (this.gatt !== client) {
      return;
    }

    let notifyChar: ble.BLECharacteristic | undefined;
    let writeChar: ble.BLECharacteristic | undefined;
    for (const service of services) {
      if (!sameUuid(service.serviceUuid, SERVICE_UUID)) {
        continue;
      }
      for (const characteristic of service.characteristics) {
        if (sameUuid(characteristic.characteristicUuid, NOTIFY_UUID)) {
          notifyChar = characteristic;
        } else if (sameUuid(characteristic.characteristicUuid, WRITE_UUID)) {
          writeChar = characteristic;
        }
      }
    }

    if (!notifyChar || !writeChar ||
      (writeChar.properties !== undefined && writeChar.properties.write !== true)) {
      this.failLink('serviceUnavailable');
      return;
    }

    this.input = notifyChar;
    this.output = writeChar;

    try {
      await client.setCharacteristicChangeNotification(notifyChar, true);
    } catch (error) {
      if (this.gatt === client) {
        this.failLink(mapBleError(error, 'subscribeFailed'));
      }
      return;
    }

    if (this.gatt !== client) {
      return;
    }
    this.discovering = false;
    this.ready = true;
    this.finish(++this.linkId);
  }

  private async writeFrame(bytes: Uint8Array): Promise<void> {
    const client = this.gatt;
    const tx = this.output;
    const session = ++this.writeSession;
    if (!client || !tx) {
      this.failLink('writeUnavailable');
      return;
    }
    try {
      for (let offset = 0; offset < bytes.length; offset += DEFAULT_ATT_PAYLOAD) {
        if (this.gatt !== client || !this.ready || this.writeSession !== session) {
          return;
        }
        const end = Math.min(bytes.length, offset + DEFAULT_ATT_PAYLOAD);
        const chunk = bytes.slice(offset, end);
        const payload: ble.BLECharacteristic = {
          serviceUuid: tx.serviceUuid,
          characteristicUuid: tx.characteristicUuid,
          characteristicValue: chunk.buffer,
          descriptors: tx.descriptors,
          properties: tx.properties,
          characteristicValueHandle: tx.characteristicValueHandle
        };
        await client.writeCharacteristicValue(payload, ble.GattWriteType.WRITE);
      }
      if (this.gatt !== client || !this.ready || this.writeSession !== session) {
        return;
      }
      this.finish(null);
    } catch (error) {
      if (this.gatt === client && this.writeSession === session) {
        this.failLink(mapBleError(error, 'writeFailed'));
      }
    }
  }

  private begin(result: MethodResult, limitMs: number, expire: () => void): void {
    this.pending = result;
    this.schedule(limitMs, expire);
  }

  private schedule(limitMs: number, expire: () => void): void {
    this.clearDeadline();
    this.deadline = setTimeout(() => {
      this.deadline = undefined;
      expire();
    }, limitMs);
  }

  private clearDeadline(): void {
    if (this.deadline !== undefined) {
      clearTimeout(this.deadline);
      this.deadline = undefined;
    }
  }

  private finish(value?: Any, error?: string): void {
    this.clearDeadline();
    const result = this.pending;
    this.pending = undefined;
    if (!result) {
      return;
    }
    if (error === undefined) {
      result.success(value ?? null);
    } else {
      result.error(error, '', null);
    }
  }

  private stopScan(): void {
    this.finishDiscovery = undefined;
    const scanner = this.scanner;
    const callback = this.scanCallback;
    this.scanner = undefined;
    this.scanCallback = undefined;
    if (!scanner) {
      return;
    }
    try {
      if (callback) {
        scanner.off('BLEDeviceFind', callback);
      }
      scanner.stopScan().catch(() => {
        // Ignore teardown errors if Bluetooth was turned off or permission revoked.
      });
    } catch (_) {
      // Ignore teardown errors if Bluetooth was turned off or permission revoked.
    }
  }

  private failLink(error: string): void {
    this.stopScan();
    this.releaseLink();
    this.finish(undefined, error);
  }

  private releaseLink(): void {
    const previous = this.gatt;
    const connectionCallback = this.connectionCallback;
    const characteristicCallback = this.characteristicCallback;
    this.gatt = undefined;
    this.connectedAddress = undefined;
    this.connectedDeviceId = undefined;
    this.connectedRawDeviceId = undefined;
    this.connectionCallback = undefined;
    this.characteristicCallback = undefined;
    this.input = undefined;
    this.output = undefined;
    this.discovering = false;
    this.writeSession++;
    if (this.ready) {
      this.events?.success([this.linkId, null]);
    }
    this.ready = false;
    if (!previous) {
      return;
    }
    try {
      if (connectionCallback) {
        previous.off('BLEConnectionStateChange', connectionCallback);
      }
    } catch (_) {
      // Best-effort cleanup during teardown.
    }
    try {
      if (characteristicCallback) {
        previous.off('BLECharacteristicChange', characteristicCallback);
      }
    } catch (_) {
      // Best-effort cleanup during teardown.
    }
    try {
      previous.disconnect();
    } catch (_) {
      // Best-effort disconnect during teardown.
    }
    try {
      previous.close();
    } catch (_) {
      // Best-effort close during teardown.
    }
  }

  private loadOrCreateOwner(): Uint8Array {
    const saved = this.readFileBytes(this.ownerPath);
    if (saved !== null) {
      if (saved.length !== 16 || isAllZero(saved)) {
        throw new Error('Invalid BLE owner');
      }
      return saved;
    }
    const random = cryptoFramework.createRandom();
    let created: Uint8Array;
    do {
      created = new Uint8Array(random.generateRandomSync(16).data);
    } while (created.length !== 16 || isAllZero(created));
    this.writeAtomic(this.ownerPath, created);
    return created;
  }

  private readSavedAddress(): string | null {
    const saved = this.readFileBytes(this.addressPath);
    if (saved === null) {
      return null;
    }
    return normalizeAddress(decodeAscii(saved));
  }

  private readSavedPeerId(): string | null {
    const saved = this.readFileBytes(this.peerPath);
    if (saved === null) {
      return null;
    }
    const parts = decodeAscii(saved).split('\n');
    return parts.length >= 2 ? normalizeAddress(parts[1]) : null;
  }

  private readMappedPeerId(address: string): string | null {
    const saved = this.readFileBytes(this.peerPath);
    if (saved === null) {
      return null;
    }
    const parts = decodeAscii(saved).split('\n');
    if (parts.length < 2) {
      return null;
    }
    const bound = normalizeAddress(parts[0]);
    const peer = normalizeAddress(parts[1]);
    return bound === address ? peer : null;
  }

  private removeFileIfExists(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (_) {
      // Best-effort cleanup of optional peer mapping file.
    }
  }

  private readFileBytes(path: string): Uint8Array | null {
    if (!fileIo.accessSync(path)) {
      return null;
    }
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const size = fileIo.statSync(file.fd).size;
      const buffer = new ArrayBuffer(size);
      if (size > 0) {
        const read = fileIo.readSync(file.fd, buffer);
        return new Uint8Array(buffer.slice(0, read));
      }
      return new Uint8Array(0);
    } finally {
      fileIo.closeSync(file);
    }
  }

  private writeAtomic(path: string, bytes: Uint8Array): void {
    const tempPath = `${path}.tmp`;
    const file = fileIo.openSync(
      tempPath,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY
    );
    try {
      const copy = bytes.slice();
      fileIo.writeSync(file.fd, copy.buffer);
    } finally {
      fileIo.closeSync(file);
    }
    fileIo.renameSync(tempPath, path);
  }

  close(): void {
    this.closed = true;
    const permissionResult = this.permissionResult;
    this.requestingPermission = false;
    this.permissionResult = undefined;
    permissionResult?.error('disconnected', '', null);
    this.failLink('disconnected');
    this.events = undefined;
    this.methods.setMethodCallHandler(null);
  }
}

function normalizeAddress(raw: Any): string | null {
  if (typeof raw !== 'string') {
    return null;
  }
  const normalized = raw.trim().toUpperCase();
  return MAC_ADDRESS_RE.test(normalized) ? normalized : null;
}

function sameUuid(first: string, second: string): boolean {
  return expandUuid(first) === expandUuid(second);
}

function expandUuid(uuid: string): string {
  const upper = uuid.trim().toUpperCase();
  if (/^[0-9A-F]{4}$/.test(upper)) {
    return `0000${upper}-0000-1000-8000-00805F9B34FB`;
  }
  if (/^[0-9A-F]{8}$/.test(upper)) {
    return `${upper}-0000-1000-8000-00805F9B34FB`;
  }
  return upper;
}

function resolveDeviceName(result: ble.ScanResult): string | null {
  if (result.deviceName && result.deviceName.length > 0) {
    return result.deviceName;
  }
  if (!result.data || result.data.byteLength === 0) {
    return null;
  }
  const bytes = new Uint8Array(result.data);
  let shortened: string | null = null;
  let offset = 0;
  while (offset < bytes.length) {
    const length = bytes[offset];
    if (length === 0 || offset + 1 + length > bytes.length) {
      break;
    }
    const adType = bytes[offset + 1];
    if (adType === 0x09 || adType === 0x08) {
      const slice = bytes.slice(offset + 2, offset + 1 + length);
      const name = UTF8_DECODER.decodeToString(slice);
      if (adType === 0x09 && name.length > 0) {
        return name;
      }
      if (adType === 0x08 && name.length > 0) {
        shortened = name;
      }
    }
    offset += 1 + length;
  }
  return shortened;
}

function mapBleError(error: Object, fallback: string): string {
  const code = (error as BusinessError).code;
  if (code === PERMISSION_DENIED_CODE) {
    return 'permissionDenied';
  }
  if (code === BLUETOOTH_DISABLED_CODE) {
    return 'bluetoothOff';
  }
  return fallback;
}

function isAllZero(bytes: Uint8Array): boolean {
  for (let index = 0; index < bytes.length; index++) {
    if (bytes[index] !== 0) {
      return false;
    }
  }
  return true;
}

function encodeAscii(text: string): Uint8Array {
  const bytes = new Uint8Array(text.length);
  for (let index = 0; index < text.length; index++) {
    bytes[index] = text.charCodeAt(index) & 0x7f;
  }
  return bytes;
}

function decodeAscii(bytes: Uint8Array): string {
  let result = '';
  for (let index = 0; index < bytes.length; index++) {
    result += String.fromCharCode(bytes[index]);
  }
  return result;
}
