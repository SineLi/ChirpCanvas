
import { FlutterAbility, FlutterEngine, MethodChannel } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { HitLogChannel } from './HitLogChannel';

export default class EntryAbility extends FlutterAbility {
  private hitLogChannel?: MethodChannel;
  private hitLog?: HitLogChannel;

  configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    GeneratedPluginRegistrant.registerWith(flutterEngine)
    this.hitLog = new HitLogChannel(this.context);
    this.hitLogChannel = new MethodChannel(flutterEngine.getDartExecutor(), 'chirpcanvas/hit_log');
    this.hitLogChannel.setMethodCallHandler(this.hitLog);
  }

  cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
    this.hitLogChannel?.setMethodCallHandler(null);
    this.hitLog?.close().catch((error: Error) => console.error(`关闭识别记录数据库失败 ${error}`));
    super.cleanUpFlutterEngine(flutterEngine);
  }
}
