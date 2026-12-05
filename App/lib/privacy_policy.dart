// Increment the version when a new policy needs consent.
const privacyPolicyVersion = 2;

class LegalSection {
  const LegalSection({required this.heading, required this.paragraphs});

  final String heading;
  final List<String> paragraphs;
}

class LegalDocument {
  const LegalDocument({
    required this.title,
    required this.metadata,
    this.intro,
    required this.sections,
  });

  final String title;
  final List<({String label, String value})> metadata;
  final String? intro;
  final List<LegalSection> sections;
}

const userAgreementDocument = LegalDocument(
  title: '用户协议',
  metadata: [
    (label: '版本', value: '【版本号，如 1.0】'),
    (label: '生效日期', value: '【YYYY年MM月DD日】'),
    (label: '开发者', value: '【个人开发者姓名】'),
    (label: '联系邮箱', value: '【邮箱】'),
  ],
  sections: [
    LegalSection(
      heading: '1. 适用范围',
      paragraphs: [
        '本协议适用于 ChirpCanvas 的 Android、HarmonyOS NEXT 及网页版本。使用前请阅读本协议与《隐私政策》，点击同意即表示接受本协议内容。配套相框硬件的音频与数据处理说明见下方《隐私政策》。',
      ],
    ),
    LegalSection(
      heading: '2. 功能与参考边界',
      paragraphs: [
        '本应用用于配对与管理 ChirpCanvas 鸟鸣相框，提供校时、位置与识别计划同步，以及识别记录与鸟种资料浏览；未连接相框时亦可浏览本地内容及演示功能。',
        '受环境噪音、距离及设备收录鸟种范围限制，识别结果与鸟种资料仅供日常观鸟参考，不作为科研数据或正式鉴定依据。',
      ],
    ),
    LegalSection(
      heading: '3. 本地记录',
      paragraphs: [
        '本应用不设账号，不提供云端备份或跨设备同步。所有识别记录及设置均保存于当前设备、浏览器或相框本地，离线状态下仍可查看。卸载应用、清除应用或浏览器数据，或在相框上长按恢复出厂设置，均会清除对应一端的记录且无法恢复。',
      ],
    ),
    LegalSection(
      heading: '4. 版权与第三方内容',
      paragraphs: [
        '本应用软件、界面设计及内置鸟种插画由开发者及各自权利人享有权利，未经许可不得复制、修改或用于商业用途。',
        '开启联网后显示的鸟种参考照片来自 iNaturalist，其作者、来源与许可协议可在鸟种详情中查看，使用时请遵守对应许可。点击「查看鸟种百科」将通过系统浏览器打开第三方网站，其内容与服务由对应网站运营方负责。城市参考坐标基于 GeoNames 开放数据（CC BY 4.0），所涉开源软件许可可在「关于 → 开源许可」中查阅。',
      ],
    ),
    LegalSection(
      heading: '5. 变更与联系',
      paragraphs: [
        '因功能调整需要修订本协议时，应用内将公布新版本及生效日期；涉及重要权益的变更会提示重新确认。你可随时停止使用并清除本地数据。如有疑问或相关请求，请发邮件至页面顶部的邮箱。',
      ],
    ),
  ],
);

const privacyPolicyDocument = LegalDocument(
  title: '隐私政策',
  metadata: [
    (label: '版本', value: '【版本号，如 1.0】'),
    (label: '更新与生效日期', value: '【YYYY年MM月DD日】'),
    (label: '开发者', value: '【个人开发者姓名】'),
    (label: '联系邮箱', value: '【邮箱】'),
  ],
  intro:
      'ChirpCanvas 采用离线本地运行模式，不设账号，不收集个人身份信息，也不接入第三方广告或统计服务。配套相框不保留录音，应用必要权限仅有蓝牙，且支持完全离线使用。',
  sections: [
    LegalSection(
      heading: '1. 音频处理',
      paragraphs: [
        '手机及网页应用均不申请或使用麦克风。环境声音仅由配套相框处理。在官方发布的正式固件下，相框采集的环境声音只在内存中实时识别，处理完毕立即丢弃，不保存为录音文件。',
        '相框存储及通过蓝牙同步至应用的内容，仅为时间与对应鸟种记录；蓝牙连接不传输音频，相框本身亦不接入互联网，不会向任何服务器发送音频或记录。你可随时在应用中关闭「按计划识别」总开关或设置暂停时段；长按相框恢复出厂设置会清除相框端的全部记录与配对关系。',
      ],
    ),
    LegalSection(
      heading: '2. 权限说明',
      paragraphs: [
        '以下权限仅在支持对应功能的平台和版本中按需请求。',
        '蓝牙是连接与同步相框所需的唯一必要权限，用于搜索附近相框、配对、自动校时及同步记录。暂未连接相框时可在引导页跳过配对，先浏览应用内的鸟种资料；网页版则在你主动点击后调起浏览器设备选择器进行连接。',
        '相机与近似定位均为可选权限。仅当你主动切换至「扫码」配对时请求相机权限，用于现场识别相框上的二维码，不拍摄、录像或保存图片，改用蓝牙搜索则无需相机权限。仅当你主动点击「使用当前位置」时单次读取粗略位置及当地时区，发送给相框用于计算本地日出日落，本机仅保留最近一次确认的位置；你亦可随时改用手动选择城市或跳过位置设置，均不需要定位权限。',
      ],
    ),
    LegalSection(
      heading: '3. 联网与外部链接',
      paragraphs: [
        '应用内的「允许 App 访问网络」默认关闭。完全不联网时，配对相框、调整识别计划、查看识别记录及内置鸟种插画均可正常使用。',
        '开启联网开关后，应用仅在你查看鸟种详情时从图片平台 iNaturalist 下载参考照片，不会向外上传识别记录、位置或使用情况（图片平台仅会收到加载图片必需的常规网络访问信息，例如 IP 地址）。',
        '点击鸟种详情中的「查看鸟种百科」将调用系统浏览器访问外部网站（如懂鸟网），页面跳转后由外部浏览器与目标网站处理，不受应用内联网开关限制。使用网页版时，打开或刷新页面需联网加载页面本身，加载完成后识别记录与设置仍保存在当前浏览器本地。',
      ],
    ),
    LegalSection(
      heading: '4. 数据管理与清除',
      paragraphs: [
        '你可在「相框设置 → 位置与隐私」中随时修改或清除位置，随时关闭联网开关，或在系统设置中撤回蓝牙、相机及定位权限。',
        '如需清除本地记录，可在系统设置中清除应用数据或卸载应用（网页版可在浏览器中清除本站数据）；清除相框端记录则长按相框恢复出厂设置即可。',
      ],
    ),
    LegalSection(
      heading: '5. 未成年人',
      paragraphs: [
        '本应用并非面向未满 14 周岁儿童设计，亦不收集个人身份信息。如你未满 18 周岁，请在监护人同意下阅读并参照使用；监护人如有疑问，可清除本机数据或发邮件联系。',
      ],
    ),
    LegalSection(
      heading: '6. 更新与联系',
      paragraphs: [
        '功能、权限或相框固件发生变化时，本政策将同步更新并注明生效日期；涉及重要变动时，下次打开应用会提示重新确认。',
        '如有任何疑问、建议或请求，请发送邮件至 【邮箱】，我们将在收到后 15 个工作日内回复处理。',
      ],
    ),
  ],
);
