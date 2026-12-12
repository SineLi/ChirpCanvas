// Increment the version when a new policy needs consent.
const privacyPolicyVersion = 2;

const _defaultPolicyDate = '2026年12月6日';
const _privacyPublisher = String.fromEnvironment('CHIRPCANVAS_PUBLISHER');
const _privacyContactEmail = String.fromEnvironment(
  'CHIRPCANVAS_CONTACT_EMAIL',
);
const _privacyPolicyDate = String.fromEnvironment(
  'CHIRPCANVAS_POLICY_DATE',
  defaultValue: _defaultPolicyDate,
);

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

LegalDocument buildPrivacyPolicyDocument({
  String publisher = _privacyPublisher,
  String contactEmail = _privacyContactEmail,
  String policyDate = _privacyPolicyDate,
}) {
  final cleanPublisher = publisher.trim();
  final cleanEmail = contactEmail.trim();
  final trimmedDate = policyDate.trim();
  final cleanDate = trimmedDate.isEmpty ? _defaultPolicyDate : trimmedDate;

  return LegalDocument(
    title: '隐私政策',
    metadata: [
      if (cleanPublisher.isNotEmpty) (label: '开发者', value: cleanPublisher),
      if (cleanEmail.isNotEmpty) (label: '联系邮箱', value: cleanEmail),
      (label: '更新与生效日期', value: cleanDate),
    ],
    intro: cleanPublisher.isNotEmpty
        ? 'ChirpCanvas 是由$cleanPublisher（以下简称“我们”）为您提供的，用于连接与管理 ChirpCanvas 鸟鸣电子相框的应用。本隐私声明由我们为处理您的个人信息而制定。\n\n我们非常重视您的个人信息和隐私保护，将会按照法律要求和业界成熟的安全标准，为您的个人信息提供相应的安全保护措施。'
        : 'ChirpCanvas 是一款用于连接与管理 ChirpCanvas 鸟鸣电子相框的开源应用。本隐私政策用于说明应用对您个人信息的处理方式。\n\n我们非常重视您的个人信息和隐私保护，将会按照法律要求和业界成熟的安全标准，为您的个人信息提供相应的安全保护措施。',
    sections: [
      const LegalSection(
        heading: '1. 我们如何收集和使用您的个人信息',
        paragraphs: [
          '我们仅在有合法性基础的情形下才会使用您的个人信息。根据适用的法律，我们可能会基于您的同意、为履行/订立您与我们的合同所必需、履行法定义务所必需等合法性基础，使用您的个人信息。',
          '1.1 我们为您提供了基本功能服务和全量功能服务，您可以前往首次引导页或“相框设置 → 位置与隐私 → 允许 App 访问网络”进行选择，不同设备或版本其路径可能存在差异，具体以您当前使用的设备为准。在基本功能服务下不收集个人信息，仅提供相框配对、校时、手动选择城市、识别计划设置、本地识别记录及内置鸟种插画查看基本功能，不提供在线鸟种参考照片加载等其他附加功能，这可能会影响您的使用体验。',
        ],
      ),
      const LegalSection(
        heading: '2. 设备权限调用',
        paragraphs: [
          '位置（获取设备模糊位置信息）：仅在您主动点击“使用当前位置”时单次获取模糊位置，发送给相框用于计算当地日出日落时间，也可手动选择城市或跳过。',
          '设备发现和连接（接入蓝牙并使用蓝牙能力）：用于搜索、配对 ChirpCanvas 电子相框，并同步时间、位置、识别计划与识别记录。',
        ],
      ),
      const LegalSection(
        heading: '3. 管理您的个人信息',
        paragraphs: [
          '关于您的个人信息，您可以通过以下方式，行使查阅、复制、更正、删除等法定权利。',
          '3.1 信息更正：当您需要更新您的个人信息，或发现我们处理您的个人信息有误时，您有权作出更正或更新。您可以前往“相框设置 → 位置与隐私”，访问并修改您的相框位置设置。',
          '3.2 信息删除：前往“相框设置 → 位置与隐私”，选择“清除本地识别记录”可删除本应用保存的识别记录；连接相框后，可在位置卡片中选择“清除位置”。您也可在系统设置中清除应用数据，或在浏览器中清除本站点数据。',
          '3.3 撤销同意：如果您需撤销位置、蓝牙及网络访问权限处理您的信息，您可以前往“相框设置 → 位置与隐私”，或“系统设置 → 应用权限管理”来撤销您的同意。',
          '如您对您的数据主体权利有进一步要求或存在任何疑问、意见或建议，可通过本声明中“如何联系我们”章节中所述方式与我们取得联系，并行使您的相关权利。',
        ],
      ),
      const LegalSection(
        heading: '4. 信息存储地点及期限',
        paragraphs: [
          '4.1 我们承诺，除法律法规另有规定外，我们对您的信息的保存期限应当为实现处理目的所必要的最短时间。',
          '4.2 上述信息将会传输并保存至用户本地设备（无云端存储），不会上传至任何开发者或第三方的服务器。',
        ],
      ),
      const LegalSection(
        heading: '5. 本地处理、音频与使用说明',
        paragraphs: [
          '本应用不设账号、不提供云端存储，也不接入第三方广告或统计服务，所有识别记录与设置均保存在您的设备及已配对的相框本地。应用不申请或使用麦克风；在官方固件下，相框采集的环境声音仅在内存中实时识别后立即丢弃，不保存录音文件，蓝牙不传输音频，相框本身不联网。',
          '应用内的“允许 App 访问网络”默认关闭；开启后仅在查看鸟种详情时从 iNaturalist 加载参考照片，不向外上传识别记录或位置信息。点击“查看鸟种百科”将通过系统浏览器访问第三方网站（如懂鸟网），不受应用内联网开关限制。',
          '受环境噪音、距离及收录鸟种范围限制，识别结果与鸟种资料仅供日常观鸟参考，不作为科研或正式鉴定依据。在线照片许可见鸟种详情，城市参考坐标基于 GeoNames（CC BY 4.0），开源许可见应用内“关于 → 开源许可”。本应用并非面向未满 14 周岁儿童设计，亦不收集个人身份信息；未满 18 周岁请在监护人同意下使用。',
        ],
      ),
      LegalSection(
        heading: '6. 如何联系我们',
        paragraphs: cleanEmail.isNotEmpty
            ? [
                '您可通过以下方式联系我们，并行使您的相关权利，我们会尽快回复。',
                '邮箱：$cleanEmail\n我们将在收到您的反馈后 15 个工作日内回复处理。',
                '如果您对我们的回复不满意，特别是当个人信息处理行为损害了您的合法权益时，您还可以通过向有管辖权的人民法院提起诉讼、向行业自律协会或政府相关管理机构投诉等外部途径进行解决。您也可以向我们了解可能适用的相关投诉途径的信息。',
              ]
            : const [
                '如您对本隐私政策或数据处理有任何疑问、意见或建议，可通过本项目公开代码仓库的反馈渠道联系维护者。',
                '如果您对我们的回复不满意，特别是当个人信息处理行为损害了您的合法权益时，您还可以通过向有管辖权的人民法院提起诉讼、向行业自律协会或政府相关管理机构投诉等外部途径进行解决。',
              ],
      ),
    ],
  );
}

final LegalDocument privacyPolicyDocument = buildPrivacyPolicyDocument();
