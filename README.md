<div align="center">

<img src="App/assets/app_icon.png" alt="ChirpCanvas 应用图标" width="84" />

# ChirpCanvas

**一台能听出鸟鸣的彩色墨水屏相框**

<img src="user-guide/assets/studio_07_frame_and_phone.png" alt="桌面上的 ChirpCanvas 相框显示夜鹭，手机展示当天的鸟鸣记录" width="780" />

[**用户指南 PDF**](user-guide/ChirpCanvas-Guide.pdf) · [**打开网页版**](https://sineli.github.io/ChirpCanvas/) · [**鸿蒙应用市场**](https://appgallery.huawei.com/app/detail?id=com.sine.chirpcanvas) · [**Android 发布页**](https://github.com/SineLi/ChirpCanvas/releases)

</div>

把 ChirpCanvas 放在窗边，接上 USB-C 电源，完成首次配对。即使你带着手机出门，相框也会继续辨认鸟鸣。回到家，打开 App，就能看到今天清晨最早听到的是哪种鸟。

相框能识别 **255 种中国常见鸟类**。采音和识别都在一块只有 **64 MiB 内存**的 RV1103 核心板上完成。相框无需联网，不保存录音，也不通过蓝牙传输音频。

项目受 [Fugleramme](https://github.com/arnegiacomo/fugleramme) 启发。

<a id="features"></a>

## 相框画面

<p align="center">
  <img src="user-guide/assets/screen-stripes.png" width="320" alt="七只像素鸟、中文模糊时钟、日期与日出日落时间，背景合并展示六种天色" />
  <br />
  <sub>示意图将六种天色拼在一起。实际屏幕每次显示一种。</sub>
</p>

- **鸟种**　近期频繁听到的鸟会出现在屏幕下方。大鸟在后，小鸟在前，最多同屏显示 12 只。
- **时间**　上午 10:20，时钟会写成「刚刚过十点一刻」。日期旁显示农历或节气。
- **天色**　选好城市后，相框会显示当地的日出和日落时间，背景随时段切换，共有六种天色。

## 配套 App

<p align="center">
  <img src="docs/assets/app-welcome.png" width="24%" alt="欢迎页与隐私设置" />
  <img src="docs/assets/app-home.png" width="24%" alt="首页与当天的鸟鸣分布" />
  <img src="docs/assets/app-records.png" width="24%" alt="按日期查看识别记录" />
  <img src="docs/assets/app-settings.png" width="24%" alt="相框连接状态与每日识别安排" />
</p>

通过蓝牙同步相框暂存的记录，按日期或鸟名查找，也可以在「我的鸟种」里浏览图鉴。同一鸟种连续鸣叫时，记录会合并，因此记录条数不能用来估算鸟的数量。

相框默认全天识别。想让它夜间休息，可以在「每日安排」中选择「时段内暂停」，设为 22:00 至次日 07:00。每天最多可设 16 个时段。

| 平台 | 使用方式 |
| --- | --- |
| Android | 安装 APK，在 App 内扫码或用蓝牙搜索配对 |
| HarmonyOS NEXT | 5.0.5 及以上版本，已上架[华为应用市场](https://appgallery.huawei.com/app/detail?id=com.sine.chirpcanvas) |
| Web | 用 Android 或 Windows 上的 Chrome [打开网页版](https://sineli.github.io/ChirpCanvas/)，搜索相框并输入六位配对码 |

无需注册账号。App 内置 348 座城市的坐标，可手动选城市。鸟种详情默认使用本地插画，允许联网后才加载参考照片。

**首次配对前请选好常用的 App 或浏览器。** 一台相框只能绑定一个客户端。换绑需恢复出厂，会清除相框上的识别记录，请先同步。

<a id="hardware"></a>

## 硬件设计

<p align="center">
  <a href="docs/assets/chirpcanvas_studio_loop_annotated.mp4">
    <img src="docs/assets/hardware-loop.webp" width="780" alt="相框旋转展示，依次标注背面接口、底座主板与麦克风" />
  </a>
  <br />
  <a href="docs/assets/chirpcanvas_studio_loop_annotated.mp4">查看高清结构动画（MP4 · 1080p · 9 秒）</a>
</p>

整机尺寸为 64 × 56 × 110 mm，采用 USB-C 5 V 供电，无风扇。底座内的纽扣电池只在断电时为时钟供电。

| 电路板 | 主要器件与用途 |
| --- | --- |
| Core 核心板 | 30 × 30 mm，RV1103G1、64 MiB DDR2、256 MiB SPI NAND |
| Main 底板 | IM73A135 麦克风、E104-BT5005A 蓝牙模块、DS3231 实时时钟 |
| FPC 转接板 | 为 3.7 英寸、480 × 720 的彩色墨水屏提供接口与升压电路 |

## 实现与实测

| 项目 | 首板测试结果 |
| --- | --- |
| 鸟鸣识别 | 每秒处理一个 3 秒音频窗口。连续运行 45 分钟，共 2,723 窗，单窗处理耗时中位数 551 ms，P95 为 581 ms |
| 墨水屏显示 | 在原生 6 色面板上标定出 49 色。局部刷新约 14 秒，整屏刷新约 31–32 秒 |
| [有线升级](nano/firmware/scripts/wired-update/README.md) | 固件包使用 Ed25519 签名。首板 A/B 分区切换测试中，配置、识别记录和蓝牙身份均保留 |

<a id="docs"></a>

## 开发与测试

没有开发板也可以运行主机端固件测试。在 Windows（MinGW）或 Linux 上准备好 CMake 3.21+、支持 C++17 的 g++ 和 Python 3.10+，从仓库根目录运行以下命令。

~~~sh
cd nano/firmware
python scripts/dev.py all
~~~

[固件源码](nano/firmware/) · [客户端源码](App/) · [构建与发布](.github/CI.md)
<a id="开源协议与商标声明"></a>

## 许可与致谢

自研源码与脚本采用 Apache-2.0，硬件设计采用 CERN-OHL-W v2，原创插画、像素鸟图与[用户指南](user-guide/LICENSE)采用 CC BY-NC-SA 4.0。第三方模型、字体及波形表分别遵循其原有许可。

> **商标保留**：`ChirpCanvas` 名称、品牌标识及应用图标归 **SineLi** 保留所有权利，上述协议均不授予商标使用权，衍生修改品不得以官方名义分发或售卖。

**致谢**：[Fugleramme](https://github.com/arnegiacomo/fugleramme) · [BirdNET+ V3](https://zenodo.org/records/20703646) · [FrameFilm](https://github.com/kirmisaki/FrameFilm) · 香港天文台（DATA.GOV.HK）· [GeoNames](https://www.geonames.org/) · ZCOOL KuaiLe / Fredoka · CPF-Flutter · iNaturalist / 懂鸟社区。
