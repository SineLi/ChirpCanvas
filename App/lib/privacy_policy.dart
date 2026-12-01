// Increment the version when a new policy needs consent.
const privacyPolicyVersion = 2;

const privacyPolicyText = '''
这里是隐私政策占位内容。

在 Android 点按「使用当前位置」时，App 会请求近似定位权限。坐标和手机系统的固定 UTC 偏移会同步到已配对的相框，最近一次确认的位置保存在本机，直到清除或更改。手动选城市和跳过位置不需要定位权限。

正式发布前，请在此补充应用如何处理位置、蓝牙配对及联网请求，以及用户如何管理这些设置。
''';
