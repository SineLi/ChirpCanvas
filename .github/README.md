# 构建与发布

CI 读取 `App/flutter-sdk.json` 中固定的 Flutter OH 版本和提交，并用 `pubspec.lock` 校验依赖。

## 自动发布（`release*` 标签）

推送匹配 `release*` 或 `release/**` 的 Git 标签（例如 `release-0.1.0`、`release/0.1.0`）会自动触发 **Release** 工作流，也可在 Actions 中选择已有 `release*` 标签手动触发：

1. **Web 校验与构建**：运行 `flutter analyze`、`flutter test`，构建路径前缀为 `/ChirpCanvas/` 的 Release Web，并校验入口、清单和图标。
2. **Android 正式签名**：构建 `armeabi-v7a`、`arm64-v8a`、`x86_64` 三个 Release APK，使用仓库现有发布密钥签名、逐包核对证书 SHA-256 指纹，生成 `SHA256SUMS.txt` 并上传为 Actions Artifact。
3. **部署 GitHub Pages**：在 Web 与 Android 全部通过后，自动部署至 [GitHub Pages](https://sineli.github.io/ChirpCanvas/)。`github-pages` 环境仅放行 `release*`、`release/*`、`release/*/*` 标签。
4. **创建草稿 Release**：在 GitHub Releases 中为该标签创建（或幂等更新）**草稿（Draft）Release**，附上三个已签名 APK 和 `SHA256SUMS.txt`，由人工核对后再点击发布。已发布的 Release 不会被覆盖。

HarmonyOS `.app` 保持本机打包、签名、验签并上传 AppGallery Connect，不纳入云端自动发布。

## Android 手动构建

在 Actions 的 **Android APKs** 工作流中选择 `main` 并手动运行。默认生成三个无签名的 Release APK。启用 `sign` 后，工作流使用现有发布密钥签名，逐个核对 APK 的证书指纹，并一并生成 `SHA256SUMS.txt`。

| 类型 | 名称 | 内容 |
| --- | --- | --- |
| Secret | `ANDROID_KEYSTORE_BASE64` | 现有 Android 发布密钥库的 Base64 文本 |
| Secret | `ANDROID_KEYSTORE_PASSWORD` | 密钥库和密钥的解锁密码 |
| Variable | `ANDROID_KEY_ALIAS` | 发布密钥别名 |
| Variable | `ANDROID_SIGNER_SHA256` | 既有发布证书的 SHA-256 指纹，纯十六进制 |

签名材料只在签名步骤可用，临时密钥库会在该步骤退出时删除。已签名产物供下载和自分发。

## HarmonyOS

在安装 DevEco Studio 26 和 Python 的 Windows runner 上添加 `chirpcanvas-ohos` 标签，并设置 `CHIRP_OHOS_ARM64_SQLITE` 为可分发的 ARM64 SQLite 运行库绝对路径。若 DevEco 安装在自定义位置，再设置 `CHIRP_DEVECO_HOME`。从 `main` 手动运行 **HarmonyOS unsigned App Pack**，下载得到 Release `.app`，在本机签名并验签后上传 AppGallery Connect。

## Web CI

推送到 `main` 以及针对 `main` 的拉取请求运行 **Flutter Web CI**，执行静态分析、Flutter 测试、Release Web 构建及 `/ChirpCanvas/` 路径前缀校验，但不自动部署。GitHub Pages 仅由 **Release** 工作流在 `release*` 标签触发时部署，站点公开，部署内容来自 `App/build/web`。
