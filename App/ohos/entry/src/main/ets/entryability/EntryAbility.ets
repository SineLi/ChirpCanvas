
import { FlutterAbility, FlutterEngine, MethodChannel } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { AppCapabilitiesChannel } from './AppCapabilitiesChannel';
import { HitLogChannel } from './HitLogChannel';
import { OhosBleBridge } from './OhosBleBridge';

export default class EntryAbility extends FlutterAbility {
  private hitLogChannel?: MethodChannel;
  private hitLog?: HitLogChannel;
  private capabilitiesChannel?: MethodChannel;
  private bleBridge?: OhosBleBridge;

  configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    GeneratedPluginRegistrant.registerWith(flutterEngine)
    this.hitLog = new HitLogChannel(this.context);
    this.hitLogChannel = new MethodChannel(flutterEngine.getDartExecutor(), 'chirpcanvas/hit_log');
    this.hitLogChannel.setMethodCallHandler(this.hitLog);
    this.capabilitiesChannel = new MethodChannel(flutterEngine.getDartExecutor(), 'chirpcanvas/ohos_capabilities');
    this.capabilitiesChannel.setMethodCallHandler(new AppCapabilitiesChannel(this.context));
    this.bleBridge = new OhosBleBridge(this.context, flutterEngine.getDartExecutor());
  }

  cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
    this.bleBridge?.close();
    this.bleBridge = undefined;
    this.hitLogChannel?.setMethodCallHandler(null);
    this.capabilitiesChannel?.setMethodCallHandler(null);
    this.hitLog?.close().catch((error: Error) => console.error(`关闭识别记录数据库失败 ${error}`));
    super.cleanUpFlutterEngine(flutterEngine);
  }
}
