import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { privacyManager } from '@kit.AppGalleryKit';
import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { geoLocationManager } from '@kit.LocationKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { Any, EventSink, MethodCall, MethodCallHandler, MethodResult, StreamHandler } from '@ohos/flutter_ohos';

const LOCATION_PERMISSION: Permissions = 'ohos.permission.APPROXIMATELY_LOCATION';
const LOCATION_TIMEOUT_MS = 15000;
const LOCATION_FAILED = 3301200;
const SCAN_CANCELED = 1000500002;
const PERMISSION_DENIED = 201;

export class AppCapabilitiesChannel implements MethodCallHandler, StreamHandler {
  private readonly context: common.UIAbilityContext;
  private locating = false;
  private scanning = false;
  private privacySubscriber?: commonEventManager.CommonEventSubscriber;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  onListen(_args: Any, events: EventSink): void {
    this.stopListeningForPrivacy();
    try {
      const subscriber = commonEventManager.createSubscriberSync({ events: ['usual.event.PRIVACY_STATE_CHANGED'] });
      this.privacySubscriber = subscriber;
      commonEventManager.subscribe(subscriber, (error) => {
        if (this.privacySubscriber === subscriber && !error) {
          events.success(null);
        }
      });
      events.success(null);
    } catch (_) {
      this.stopListeningForPrivacy();
    }
  }

  onCancel(_args: Any): void {
    this.stopListeningForPrivacy();
  }

  stopListeningForPrivacy(): void {
    const subscriber = this.privacySubscriber;
    this.privacySubscriber = undefined;
    if (subscriber) {
      try {
        commonEventManager.unsubscribe(subscriber);
      } catch (_) {
        // A stopped system service may already have released the subscription.
      }
    }
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    switch (call.method) {
      case 'openBrowser':
        await this.openBrowser(call.argument('url') as string, result);
        break;
      case 'openHostedPrivacyPolicy':
        await this.openHostedPrivacyPolicy(result);
        break;
      case 'isHostedPrivacyAgreed':
        this.readPrivacyConsent(result);
        break;
      case 'requestHostedPrivacyConsent':
        await this.requestPrivacyConsent(result);
        break;
      case 'readCurrentLocation':
        await this.readLocation(result);
        break;
      case 'scanQrCode':
        await this.scanQrCode(result);
        break;
      default:
        result.notImplemented();
    }
  }

  private readPrivacyConsent(result: MethodResult): void {
    try {
      const states = privacyManager.getAppPrivacyResult();
      const hasPrivacyStatement = states.some((state: privacyManager.AppPrivacyResult) =>
        state.type === privacyManager.AppPrivacyType.PRIVACY_AGREEMENT);
      result.success(hasPrivacyStatement && states.every((state: privacyManager.AppPrivacyResult) =>
        state.result === privacyManager.AppPrivacyResultType.FULL_MODE_AGREED));
    } catch (_) {
      result.error('unavailable', 'Could not verify hosted privacy consent', null);
    }
  }

  private async requestPrivacyConsent(result: MethodResult): Promise<void> {
    try {
      await privacyManager.requestAppPrivacyConsent(this.context);
      result.success(null);
    } catch (_) {
      result.error('unavailable', 'Could not open the system privacy dialog', null);
    }
  }

  private async openHostedPrivacyPolicy(result: MethodResult): Promise<void> {
    let policy: privacyManager.AppPrivacyLink | undefined;
    try {
      const info = privacyManager.getAppPrivacyMgmtInfo();
      policy = info.privacyInfo.find((link: privacyManager.AppPrivacyLink) =>
        link.type === privacyManager.AppPrivacyLinkType.PRIVACY_STATEMENT_LINK);
    } catch (_) {
      result.error('unavailable', 'Could not query the hosted privacy policy', null);
      return;
    }
    if (policy === undefined) {
      result.error('unavailable', 'No hosted privacy policy was returned', null);
      return;
    }
    await this.openBrowser(policy.url, result);
  }

  private async openBrowser(url: string, result: MethodResult): Promise<void> {
    try {
      if (typeof url !== 'string' || !url.startsWith('https://')) {
        result.error('invalid_url', 'Expected an HTTPS URL', null);
        return;
      }
      await this.context.openLink(url, { appLinkingOnly: false });
      result.success(null);
    } catch (_) {
      result.error('unavailable', 'Could not open the system browser', null);
    }
  }

  private async readLocation(result: MethodResult): Promise<void> {
    if (this.locating) {
      result.error('busy', 'A position request is already running', null);
      return;
    }
    this.locating = true;
    let fixStartedAt: number | undefined;
    try {
      if (!geoLocationManager.isLocationEnabled()) {
        result.error('unavailable', 'System location is turned off', null);
        return;
      }
      const permissions = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(
        this.context, [LOCATION_PERMISSION]
      );
      if (permissions.authResults[0] !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        result.error('denied', 'Approximate location permission was denied', null);
        return;
      }

      fixStartedAt = Date.now();
      const location = await geoLocationManager.getCurrentLocation({
        locatingPriority: geoLocationManager.LocatingPriority.PRIORITY_LOCATING_SPEED,
        locatingTimeoutMs: LOCATION_TIMEOUT_MS
      });
      result.success(new Map<string, number>([
        ['latitude', location.latitude],
        ['longitude', location.longitude]
      ]));
    } catch (error) {
      const code = (error as BusinessError).code;
      // A failed fix can also mean no provider. Report timeout when the request used its time budget.
      const timedOut = code === LOCATION_FAILED && fixStartedAt !== undefined &&
        Date.now() - fixStartedAt >= LOCATION_TIMEOUT_MS - 500;
      result.error(code === PERMISSION_DENIED ? 'denied' : timedOut ? 'timeout' : 'unavailable',
        'Could not get the device position', null);
    } finally {
      this.locating = false;
    }
  }

  private async scanQrCode(result: MethodResult): Promise<void> {
    if (this.scanning) {
      result.error('busy', 'The system scanner is already open', null);
      return;
    }
    this.scanning = true;
    try {
      const code = await scanBarcode.startScanForResult(this.context, {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableAlbum: true
      });
      result.success(code.originalValue);
    } catch (error) {
      if ((error as BusinessError).code === SCAN_CANCELED) {
        result.success(null);
      } else {
        result.error('unavailable', 'Could not open the system scanner', null);
      }
    } finally {
      this.scanning = false;
    }
  }
}
