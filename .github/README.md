# 构建与发布

CI 读取 `App/flutter-sdk.json` 中固定的 Flutter OH 版本和提交，并用 `pubspec.lock` 校验依赖。

## Android

在 Actions 的 **Android APKs** 工作流中选择 `main` 并手动运行。默认生成三个无签名的 Release APK。启用 `sign` 后，工作流使用现有发布密钥签名，并逐个核对 APK 的证书指纹。

| 类型 | 名称 | 内容 |
| --- | --- | --- |
| Secret | `ANDROID_KEYSTORE_BASE64` | 现有 Android 发布密钥库的 Base64 文本 |
| Secret | `ANDROID_KEYSTORE_PASSWORD` | 密钥库和密钥的解锁密码 |
| Variable | `ANDROID_KEY_ALIAS` | 发布密钥别名 |
| Variable | `ANDROID_SIGNER_SHA256` | 既有发布证书的 SHA-256 指纹，纯十六进制 |

签名材料只在签名步骤可用，临时密钥库会在该步骤退出时删除。已签名产物供下载和自分发。

## HarmonyOS

在安装 DevEco Studio 26 和 Python 的 Windows runner 上添加 `chirpcanvas-ohos` 标签，并设置 `CHIRP_OHOS_ARM64_SQLITE` 为可分发的 ARM64 SQLite 运行库绝对路径。若 DevEco 安装在自定义位置，再设置 `CHIRP_DEVECO_HOME`。从 `main` 手动运行 **HarmonyOS unsigned App Pack**，下载得到 Release `.app`，在本机签名并验签后上传 AppGallery Connect。

## Web

推送到 `main` 会构建 Flutter Web，测试项目路径下的入口、安装清单及图标，再部署至 [GitHub Pages](https://sineli.github.io/ChirpCanvas/)。拉取请求运行相同检查。站点使用项目路径 `/ChirpCanvas/`，Flutter 保持默认的哈希路由，清单中的入口和作用域相对于站点根目录。Pages 站点公开，部署内容来自 `App/build/web`。部署使用 GitHub Actions 提供的权限。
