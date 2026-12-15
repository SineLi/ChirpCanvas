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
const BLUETOOTH_DISABLED_CODE = 2900003;
const REAL_ADDRESS_FILTER_MIN_API = 23;
const MAC_ADDRESS_RE = /^([0-9A-F]{2}:){5}[0-9A-F]{2}$/;
const FRAME_IDENTITY_RE = /^[0-9a-f]{32}$/;
const UTF8_DECODER = util.TextDecoder.create('utf-8', { ignoreBOM: true });

enum PeerPersistence { Unavailable = 'unavailable', Failed = 'failed', Persistent = 'persistent' }

interface PeerMapping {
  deviceId: string;
  realAddress: string | null;
  persistence: PeerPersistence;
  identity: string | null;
}

interface StoredBinding extends PeerMapping {
  address: string;
}

interface ScanTarget {
  binding: string;
  deviceId: string | null;
  realAddress: string | null;
  failure: string;
}

export class OhosBleBridge implements MethodCallHandler, StreamHandler {
  private readonly context: common.UIAbilityContext;
  private readonly methods: MethodChannel;
  private readonly eventChannel: EventChannel;
  private readonly ownerPath: string;
  private readonly addressPath: string;
  private readonly peerPath: string;
  private readonly bindingPath: string;
  private readonly pendingPath: string;
  private events?: EventSink;
  private pending?: MethodResult;
  private deadline?: number;
  private requestingPermission = false;
  private permissionResult?: MethodResult;
  private permissionMethod?: string;
  private radioEpoch = 0;
  private adapterStateCallback?: (state: access.BluetoothState) => void;
  private scanner?: ble.BleScanner;
  private scanCallback?: (report: ble.ScanReport) => void;
  private scanStarted?: Promise<void>;
  private stoppingScanner?: ble.BleScanner;
  private stoppingStart?: Promise<void>;
  private scanStopped: Promise<boolean> = Promise.resolve(true);
  private finishDiscovery?: (error?: string) => Promise<boolean>;
  private gatt?: ble.GattClientDevice;
  private connectedAddress?: string;
  private connectedDeviceId?: string;
  private connectedRawDeviceId?: string;
  private connectedRealAddress?: string;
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
    this.bindingPath = `${context.filesDir}/ble_binding`;
    this.pendingPath = `${context.filesDir}/ble_pending_binding`;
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
        case 'bindingIdentity': {
          const address = normalizeAddress(call.args);
          result.success(address === null ? null : this.readPeerMapping(address)?.identity ?? null);
          break;
        }
        case 'stagePairing':
          this.stagePairing(normalizeIdentity(call.args), result);
          break;
        case 'discardPairing':
          if (this.ready) this.removePendingPairing(normalizeIdentity(call.args));
          result.success(null);
          break;
        case 'hasPendingPairing':
          result.success(this.readPendingPairings().length > 0 || this.readSavedAddress() !== null);
          break;
        case 'pendingPairing':
          result.success(this.matchPendingPairing(normalizeIdentity(call.args))?.address ?? null);
          break;
        case 'rememberAddress': {
          const address = normalizeAddress(call.args);
          if (address === null) result.error('badAddress', '', null);
          else this.rememberAddress(address, null, true, result);
          break;
        }
        case 'commitPairing':
        case 'rememberConnectionMapping': {
          const args: Any = call.args;
          if (!Array.isArray(args)) {
            result.error('badAddress', '', null);
            break;
          }
          const address = normalizeAddress(args[0]);
          if (address === null) result.error('badAddress', '', null);
          else this.rememberAddress(address, normalizeIdentity(args[1]), call.method === 'commitPairing', result);
          break;
        }
        case 'disconnect':
          this.radioEpoch++;
          this.cancelPermission();
          this.failLink('disconnected');
          result.success(null);
          break;
        case 'cancelScan': {
          if (this.permissionMethod === 'scan' || this.permissionMethod === 'requestBluetoothPermission') {
            this.cancelPermission();
          }
          const finishDiscovery = this.finishDiscovery;
          if (finishDiscovery) {
            finishDiscovery('cancelled').then(() => result.success(null));
          } else {
            result.success(null);
          }
          break;
        }
        case 'requestBluetoothPermission':
        case 'scan':
        case 'connect':
        case 'restoreConnection':
        case 'connectNearby':
        case 'connectQr':
        case 'rediscover':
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
      const epoch = this.radioEpoch;
      this.finishDiscovery().then((stopped) => {
        if (this.closed || this.radioEpoch !== epoch) {
          result.error('cancelled', '', null);
        } else if (!stopped) {
          result.error('stopFailed', '', null);
        } else {
          this.handleRadioCall(call, result);
        }
      });
      return;
    }
    if (this.pending || this.requestingPermission) {
      result.error('busy', '', null);
      return;
    }
    if (this.hasBluetoothPermission()) {
      this.radio(call, result);
      return;
    }
    if (call.method === 'write' || call.method === 'restoreConnection') {
      result.error('permissionDenied', '', null);
      return;
    }
    this.requestingPermission = true;
    this.permissionResult = result;
    this.permissionMethod = call.method;
    abilityAccessCtrl.createAtManager()
      .requestPermissionsFromUser(this.context, [BLUETOOTH_PERMISSION])
      .then((response) => {
        if (this.permissionResult !== result) {
          return;
        }
        this.requestingPermission = false;
        this.permissionResult = undefined;
        this.permissionMethod = undefined;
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
        this.permissionMethod = undefined;
        result.error('permissionDenied', '', null);
      });
  }

  private cancelPermission(): void {
    const result = this.permissionResult;
    this.requestingPermission = false;
    this.permissionResult = undefined;
    this.permissionMethod = undefined;
    result?.error('cancelled', '', null);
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

  private stagePairing(identity: string | null, result: MethodResult): void {
    if (!this.ready || !this.connectedAddress || !this.connectedDeviceId) {
      result.error('disconnected', '', null);
      return;
    }
    // Keep an intent per peer. A failed attempt on a second frame must
    // never replace the only evidence of a lost Bind acknowledgement.
    const intents = this.readPendingPairings();
    const saved = this.readBindingRecord(this.bindingPath);
    const prior = saved && this.matchesConnectedPeer(saved, identity) ? saved :
      intents.find((entry) => this.matchesConnectedPeer(entry, identity));
    const address = prior?.address ?? this.connectedAddress;
    const others = intents.filter((entry) => !this.matchesConnectedPeer(entry, identity));
    if ((saved && saved.address === address && saved !== prior) ||
      others.some((entry) => entry.address === address)) {
      // The OS can reassign a virtual address. Do not reuse another
      // frame's history key even when the new pairing code is correct.
      result.error('identityUnverified', '', null);
      return;
    }
    const pending: StoredBinding = {
      address,
      deviceId: this.connectedDeviceId,
      realAddress: this.connectedRealAddress ?? null,
      persistence: PeerPersistence.Unavailable,
      identity
    };
    others.push(pending);
    this.writePendingPairings(others);
    result.success(address);
  }

  private matchPendingPairing(identity: string | null): StoredBinding | null {
    if (!this.ready) return null;
    const pending = this.readPendingPairings().find((entry) => this.matchesConnectedPeer(entry, identity));
    if (pending) return pending;
    const saved = this.readBindingRecord(this.bindingPath);
    return saved && this.matchesConnectedPeer(saved, identity) ? saved : null;
  }

  private matchesConnectedPeer(record: StoredBinding, identity: string | null): boolean {
    if (record.identity !== null) {
      return identity === record.identity;
    }
    if (record.realAddress !== null && this.connectedRealAddress !== undefined) {
      return record.realAddress === this.connectedRealAddress;
    }
    return record.deviceId === this.connectedDeviceId && this.isValidRandomDeviceId(record.deviceId);
  }

  private async rememberAddress(address: string, identity: string | null, newBinding: boolean,
    result: MethodResult): Promise<void> {
    try {
      const previousAddress = this.readSavedAddress();
      const previousPeer = previousAddress === null ? null : this.readPeerMapping(previousAddress);
      const pending = newBinding ? this.matchPendingPairing(identity) : null;
      const peerId = this.connectedDeviceId;
      const checkedIdentity = identity !== null && previousPeer?.identity === identity;
      if (!this.ready || !peerId ||
        (newBinding && this.connectedAddress !== address && pending?.address !== address) ||
        (!newBinding && (previousAddress !== address ||
          (previousPeer?.identity != null && !checkedIdentity) ||
          (this.connectedAddress !== address && !checkedIdentity)))) {
        result.error('identityUnverified', '', null);
        return;
      }
      const record: StoredBinding = {
        address,
        deviceId: peerId,
        realAddress: this.connectedRealAddress ?? (previousAddress === address ? previousPeer?.realAddress : null) ?? null,
        persistence: previousPeer?.deviceId === peerId ? previousPeer.persistence : PeerPersistence.Unavailable,
        identity
      };
      const saved = this.readBindingRecord(this.bindingPath);
      if (!saved || saved.address !== address || saved.deviceId !== peerId ||
        saved.realAddress !== record.realAddress || saved.identity !== identity) {
        this.writeBindingRecord(this.bindingPath, record);
      }
      if (newBinding) this.removePendingPairing(identity);

      // The recoverable App record is already durable. The platform call may
      // fail or outlive this link, and must not hold up the pairing response.
      this.updatePersistence(record, this.connectedRawDeviceId ?? peerId, previousPeer?.deviceId);
      result.success(null);
    } catch (_) {
      result.error('storageUnavailable', '', null);
    }
  }

  private readPendingPairings(): StoredBinding[] {
    const bytes = this.readFileBytes(this.pendingPath);
    // The original single five-line record is a one-element journal.
    return bytes === null ? [] : decodeAscii(bytes).split('|').map((entry) => this.parseBindingRecord(entry));
  }

  private writePendingPairings(records: StoredBinding[]): void {
    if (records.length === 0) {
      if (fileIo.accessSync(this.pendingPath)) fileIo.unlinkSync(this.pendingPath);
      return;
    }
    this.writeAtomic(this.pendingPath, encodeAscii(records.map((entry) => this.bindingText(entry)).join('|')));
  }

  private removePendingPairing(identity: string | null): void {
    try {
      const intents = this.readPendingPairings();
      // This is still the connection that just received the Bind reply.
      // Legacy peers may lack both a stable identity and a persistent alias.
      const others = intents.filter((entry) =>
        !this.matchesConnectedPeer(entry, identity) &&
        !(identity === null && entry.identity === null &&
          entry.address === this.connectedAddress && entry.deviceId === this.connectedDeviceId));
      if (others.length !== intents.length) this.writePendingPairings(others);
    } catch (_) {
      // A leftover intent can only reauthorize the same verified frame.
    }
  }

  private async updatePersistence(record: StoredBinding, rawDeviceId: string, previousPeer?: string): Promise<void> {
    try {
      const persistence = await this.persistPeerDeviceId(record.deviceId, rawDeviceId);
      const current = this.readBindingRecord(this.bindingPath);
      if (!current || current.address !== record.address || current.deviceId !== record.deviceId ||
        current.realAddress !== record.realAddress || current.identity !== record.identity) {
        return;
      }
      if (persistence !== current.persistence) {
        current.persistence = persistence;
        this.writeBindingRecord(this.bindingPath, current);
      }
      if (persistence === PeerPersistence.Persistent && previousPeer && previousPeer !== record.deviceId) {
        await access.deletePersistentDeviceId(previousPeer);
      }
    } catch (error) {
      console.warn(`ChirpBLE update persist result failed: ${(error as BusinessError).code}`);
    }
  }

  private async persistPeerDeviceId(peerId: string, rawPeerId: string): Promise<PeerPersistence> {
    if (!this.hasPermission(BLUETOOTH_PERMISSION) ||
      !this.hasPermission(PERSISTENT_MAC_PERMISSION)) {
      return PeerPersistence.Unavailable;
    }
    try {
      if (access.getPersistentDeviceIds().some((id) => normalizeAddress(id) === peerId)) {
        return PeerPersistence.Persistent;
      }
      if (this.isValidRandomDeviceId(rawPeerId)) {
        await access.addPersistentDeviceId(rawPeerId);
        return PeerPersistence.Persistent;
      }
    } catch (error) {
      console.warn(`ChirpBLE persist peer failed: ${(error as BusinessError).code}`);
    }
    return PeerPersistence.Failed;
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

  private watchAdapter(): void {
    if (this.adapterStateCallback) return;
    const callback = (state: access.BluetoothState): void => {
      if (this.closed || state !== access.BluetoothState.STATE_OFF) return;
      this.radioEpoch++;
      this.cancelPermission();
      this.failLink('bluetoothOff');
      // Once the radio is off, the system no longer owns the previous scan.
      this.stoppingScanner = undefined;
      this.stoppingStart = undefined;
      this.scanStopped = Promise.resolve(true);
    };
    try {
      access.on('stateChange', callback);
      this.adapterStateCallback = callback;
    } catch (_) {
      // Explicit stop and request deadlines still apply without this observer.
    }
  }

  private radio(call: MethodCall, result: MethodResult): void {
    if (call.method === 'requestBluetoothPermission') {
      result.success(null);
      return;
    }
    if (!this.isBluetoothEnabled()) {
      result.error('bluetoothOff', '', null);
      return;
    }
    this.watchAdapter();
    switch (call.method) {
      case 'scan':
        this.startScan(null, result);
        break;
      case 'connect':
      case 'restoreConnection':
      case 'connectNearby':
      case 'connectQr':
      case 'rediscover': {
        const address = normalizeAddress(call.args);
        if (address === null) {
          result.error('badAddress', '', null);
          return;
        }
        const target = this.scanTarget(call.method, address);
        if (target === null) {
          result.error(call.method === 'connectQr' ? 'qrAddressUnavailable' : 'identityUnverified', '', null);
          return;
        }
        this.releaseLink();
        this.startScan(target, result);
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

  private scanTarget(method: string, binding: string): ScanTarget | null {
    const exactAddressAvailable = deviceInfo.sdkApiVersion >= REAL_ADDRESS_FILTER_MIN_API;
    if (method === 'connectQr') {
      return exactAddressAvailable
        ? { binding, deviceId: null, realAddress: binding, failure: 'qrAddressUnavailable' }
        : null;
    }
    if (method === 'connectNearby') {
      return { binding, deviceId: binding, realAddress: null, failure: 'notFound' };
    }
    if (this.readSavedAddress() !== binding) {
      return null;
    }
    const mapping = this.readPeerMapping(binding);
    const peerId = mapping?.deviceId ?? binding;
    const realAddress = mapping?.realAddress ?? null;
    const validPeer = this.isValidRandomDeviceId(peerId);
    if (exactAddressAvailable && realAddress !== null && (method === 'rediscover' || !validPeer)) {
      return { binding, deviceId: null, realAddress, failure: 'identityUnverified' };
    }
    return validPeer ? { binding, deviceId: peerId, realAddress, failure: 'identityUnverified' } : null;
  }

  private async startScan(target: ScanTarget | null, result: MethodResult): Promise<void> {
    const found = new Map<string, Map<string, string>>();
    const finishDiscovery = async (error?: string): Promise<boolean> => {
      this.finishDiscovery = undefined;
      const stopping = this.stopScan();
      if (error !== undefined && this.pending === result) {
        this.finish(undefined, error);
      }
      const stopped = await stopping;
      if (this.pending === result) {
        this.finish(Array.from(found.values()), error ?? (stopped ? undefined : 'stopFailed'));
      }
      return stopped;
    };
    this.begin(result, target === null ? 3500 : 8000, () => {
      if (target === null) {
        finishDiscovery();
      } else {
        this.failLink(target.failure);
      }
    });
    if (target === null) {
      this.finishDiscovery = finishDiscovery;
    }

    const stopped = await this.waitForScanStop();
    if (this.closed || this.pending !== result ||
      (target === null && this.finishDiscovery !== finishDiscovery)) {
      return;
    }
    if (!stopped) {
      this.failLink('stopFailed');
      return;
    }

    let scanner: ble.BleScanner;
    try {
      scanner = ble.createBleScanner();
    } catch (error) {
      this.failLink(mapBleError(error, target?.failure ?? 'scanFailed'));
      return;
    }
    const filteringByRealAddress = target !== null && target.deviceId === null;
    const matches = new Map<string, ble.ScanResult>();
    let matchScheduled = false;
    const callback = (report: ble.ScanReport): void => {
      if (this.scanner !== scanner || this.scanCallback !== callback) {
        return;
      }
      for (const item of report.scanResult) {
        const deviceId = normalizeAddress(item.deviceId);
        if (deviceId === null || item.connectable === false) {
          continue;
        }
        if (target === null) {
          const name = resolveDeviceName(item);
          if (name === null || (name !== 'E104-BT5005A' && !name.startsWith('ChirpCanvas'))) {
            continue;
          }
          const entry = new Map<string, string>();
          entry.set('address', deviceId);
          entry.set('name', name);
          found.set(deviceId, entry);
          continue;
        }
        const realAddress = reportedRealAddress(item);
        const couldMatch = filteringByRealAddress || deviceId === target.deviceId;
        if (couldMatch && target.realAddress !== null && realAddress !== null &&
          realAddress !== target.realAddress) {
          this.failLink(target.failure);
          return;
        }
        if (filteringByRealAddress || deviceId === target.deviceId) {
          matches.set(deviceId, item);
        }
      }
      if (target !== null && matches.size > 0) {
        if (matches.size !== 1) {
          this.failLink(target.failure);
          return;
        }
        const connectMatch = (): void => {
          if (this.scanner !== scanner || this.scanCallback !== callback) return;
          matches.forEach((item, deviceId) => this.connectAfterScan(result, target, item, deviceId));
        };
        if (!filteringByRealAddress) {
          connectMatch();
        } else if (!matchScheduled) {
          // API 26 can report virtual IDs even with an exact real-address filter.
          // Reject conflicting results across adjacent reports before connecting.
          matchScheduled = true;
          setTimeout(connectMatch, 500);
        }
      }
    };

    this.scanner = scanner;
    this.scanCallback = callback;
    const actualAddress = target?.realAddress ?? null;
    const filters: Array<ble.ScanFilter> = filteringByRealAddress && actualAddress !== null
      ? [
          {
            serviceUuid: SERVICE_UUID,
            address: {
              address: actualAddress,
              addressType: bluetoothCommon.BluetoothAddressType.REAL,
              rawAddressType: bluetoothCommon.BluetoothRawAddressType.PUBLIC
            }
          },
          {
            serviceUuid: SERVICE_UUID,
            address: {
              address: actualAddress,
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
    try {
      scanner.on('BLEDeviceFind', callback);
      const started = scanner.startScan(filters, options);
      this.scanStarted = started;
      await started;
    } catch (error) {
      if (this.scanner === scanner) {
        console.warn(`ChirpBLE start scan failed: ${(error as BusinessError).code}`);
        this.failLink(mapBleError(error, target?.failure ?? 'scanFailed'));
      }
    }
  }

  private async waitForDiscoveryStop(stopping: Promise<boolean>): Promise<boolean> {
    let timeout: number | undefined;
    try {
      const deadline = new Promise<boolean>((resolve) => {
        timeout = setTimeout(() => resolve(false), 2000);
      });
      return await Promise.race([stopping, deadline]);
    } finally {
      if (timeout !== undefined) clearTimeout(timeout);
    }
  }

  private async connectAfterScan(result: MethodResult, target: ScanTarget, item: ble.ScanResult,
    deviceId: string): Promise<void> {
    const stopped = await this.stopScan();
    if (this.closed || this.pending !== result) {
      return;
    }
    if (!stopped) {
      this.failLink('stopFailed');
      return;
    }
    this.connectedAddress = target.binding;
    this.connectedDeviceId = deviceId;
    this.connectedRawDeviceId = item.deviceId;
    this.connectedRealAddress = reportedRealAddress(item) ?? target.realAddress ?? undefined;
    this.connectGatt(item.deviceId);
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

  private stopScan(): Promise<boolean> {
    this.finishDiscovery = undefined;
    const scanner = this.scanner;
    const callback = this.scanCallback;
    const started = this.scanStarted;
    this.scanner = undefined;
    this.scanCallback = undefined;
    this.scanStarted = undefined;
    if (scanner) {
      this.stoppingScanner = scanner;
      this.stoppingStart = started;
      if (callback) {
        try {
          scanner.off('BLEDeviceFind', callback);
        } catch (_) {
          // A late callback still fails the scanner identity check.
        }
      }
      this.scanStopped = this.waitForDiscoveryStop(this.stopScanner(scanner, started));
    }
    return this.scanStopped;
  }

  private async waitForScanStop(): Promise<boolean> {
    const previous = this.scanStopped;
    if (await previous) {
      return true;
    }
    if (previous !== this.scanStopped) {
      return this.scanStopped;
    }
    const scanner = this.stoppingScanner;
    if (!scanner) {
      return true;
    }
    // The last stop failed or timed out. Retry on the same scanner, retaining
    // its start result. No new scanner may start without a confirmed stop.
    this.scanStopped = this.waitForDiscoveryStop(this.stopScanner(scanner, this.stoppingStart));
    return this.scanStopped;
  }

  private async stopScanner(scanner: ble.BleScanner, started?: Promise<void>): Promise<boolean> {
    let startSucceeded = started !== undefined;
    try {
      await started;
    } catch (_) {
      startSucceeded = false;
    }
    if (this.stoppingScanner !== scanner) return true;
    try {
      await scanner.stopScan();
    } catch (error) {
      if (startSucceeded && this.stoppingScanner === scanner) {
        console.warn(`ChirpBLE stop scan failed: ${(error as BusinessError).code}`);
        return false;
      }
    }
    if (this.stoppingScanner === scanner) {
      this.stoppingScanner = undefined;
      this.stoppingStart = undefined;
    }
    return true;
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
    this.connectedRealAddress = undefined;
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
    if (this.readSavedAddress() !== null || this.readPendingPairings().length > 0) {
      throw new Error('Missing saved BLE owner');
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
    const record = this.readBindingRecord(this.bindingPath);
    if (record) return record.address;
    const saved = this.readFileBytes(this.addressPath);
    if (saved === null) {
      return null;
    }
    return normalizeAddress(decodeAscii(saved));
  }

  private readPeerMapping(binding: string): PeerMapping | null {
    const current = this.readBindingRecord(this.bindingPath);
    if (current) return current.address === binding ? current : null;
    const saved = this.readFileBytes(this.peerPath);
    if (saved === null) {
      return null;
    }
    const parts = decodeAscii(saved).split('\n');
    if (parts.length < 2 || normalizeAddress(parts[0]) !== binding) {
      return null;
    }
    const deviceId = normalizeAddress(parts[1]);
    if (deviceId === null) {
      return null;
    }
    // The previous format only wrote a distinct peer for QR (actual MAC) pairing.
    const realAddress = parts.length >= 3 ? normalizeAddress(parts[2]) :
      deviceId !== binding ? binding : null;
    const persistence = parts[3] === PeerPersistence.Persistent ? PeerPersistence.Persistent :
      parts[3] === PeerPersistence.Failed ? PeerPersistence.Failed : PeerPersistence.Unavailable;
    return { deviceId, realAddress, persistence, identity: null };
  }

  private readBindingRecord(path: string): StoredBinding | null {
    const bytes = this.readFileBytes(path);
    return bytes === null ? null : this.parseBindingRecord(decodeAscii(bytes));
  }

  private parseBindingRecord(text: string): StoredBinding {
    const parts = text.split('\n');
    const address = normalizeAddress(parts[0]);
    const deviceId = normalizeAddress(parts[1]);
    const identity = normalizeIdentity(parts[4]);
    if (address === null || deviceId === null || parts.length !== 5 ||
      (parts[4].length > 0 && identity === null)) {
      throw new Error('Invalid BLE binding record');
    }
    const persistence = parts[3] === PeerPersistence.Persistent ? PeerPersistence.Persistent :
      parts[3] === PeerPersistence.Failed ? PeerPersistence.Failed : PeerPersistence.Unavailable;
    return { address, deviceId, realAddress: normalizeAddress(parts[2]), persistence, identity };
  }

  private bindingText(record: StoredBinding): string {
    return `${record.address}\n${record.deviceId}\n${record.realAddress ?? ''}\n` +
      `${record.persistence}\n${record.identity ?? ''}`;
  }

  private writeBindingRecord(path: string, record: StoredBinding): void {
    this.writeAtomic(path, encodeAscii(this.bindingText(record)));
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
      if (fileIo.writeSync(file.fd, copy.buffer) !== copy.byteLength) {
        throw new Error('Incomplete BLE record write');
      }
      fileIo.fsyncSync(file.fd);
    } finally {
      fileIo.closeSync(file);
    }
    fileIo.renameSync(tempPath, path);
  }

  close(): void {
    this.closed = true;
    this.radioEpoch++;
    if (this.adapterStateCallback) {
      try {
        access.off('stateChange', this.adapterStateCallback);
      } catch (_) {
        // The callback ignores states after close.
      }
    }
    this.cancelPermission();
    this.failLink('disconnected');
    this.events = undefined;
    this.methods.setMethodCallHandler(null);
  }
}

function reportedRealAddress(result: ble.ScanResult): string | null {
  if (deviceInfo.sdkApiVersion < REAL_ADDRESS_FILTER_MIN_API) {
    return null;
  }
  const address = result.address;
  return address && address.addressType === bluetoothCommon.BluetoothAddressType.REAL
    ? normalizeAddress(address.address) : null;
}

function normalizeAddress(raw: Any): string | null {
  if (typeof raw !== 'string') {
    return null;
  }
  const normalized = raw.trim().toUpperCase();
  return MAC_ADDRESS_RE.test(normalized) ? normalized : null;
}

function normalizeIdentity(raw: Any): string | null {
  return typeof raw === 'string' && FRAME_IDENTITY_RE.test(raw) ? raw : null;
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
