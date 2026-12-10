# RV1103 首板启动裁剪

适用于首板使用的 Luckfox Pico Plus SPI NAND Buildroot 250607 派生镜像。首板的 `S21appinit` 调用 OEM 的 `RkLunch.sh`，后者加载 `/oem/usr/ko/insmod_ko.sh`。本配置保留 RGA、RKNPU、可选声卡模块、麦克风初始化、udev、SSH、USB ADB 和串口。NTP、Telnet、OEM `eth0` DHCP 和摄像头媒体栈停止随系统启动。内核、设备树、36 MiB CMA 及业务数据沿用现有设置。

## 打包与校验

在仓库根目录打包，将文件通过 ADB 放入首板的 `/run`。

```sh
tar -cf first-board-boot-trim.tar -C nano/firmware/scripts/first-board-boot-trim \
    boot-profile.sh capture-memory.sh candidate
```

确认 ADB 指向首板后，在板端将包解到 `/run` 的独立目录，从该目录运行以下命令。`check` 根据 `candidate/manifest.txt` 校验四个修改目标、候选脚本以及十个依赖文件的 SHA-256。原版和已安装的裁剪版均可检查。指纹不符时，先核对板端镜像及现有脚本差异。

```sh
sh boot-profile.sh check
sh boot-profile.sh install
sh boot-profile.sh check
```

安装后应有两个 `trimmed` 和两个 `disabled`。安装只调整下次启动的配置，当前进程和设备连接继续运行。四个原件存在原目录内以 `.chirpcanvas-boot-trim-` 开头的隐藏备份，重复安装可识别已完成的项目。确认状态后再重启，由 ADB 或串口核对恢复情况。

## 回滚与验收

恢复时将同一归档重新解到 `/run`，运行 `sh boot-profile.sh rollback`。四个目标恢复为 `original` 后，重启加载恢复后的配置。

`sh capture-memory.sh 120` 输出 120 个约 1 秒间隔的可用内存、slab、内核栈和 CMA 样本，并收集相关内核回执。可通过 ADB 将输出保存在电脑。首板沿用 `panel-d7` 的对照中，稳态可用内存中位从 2,888 KiB 增至 6,508 KiB。两次软件重启均恢复 ADB、推理和实屏全刷，未观察到 OOM，持久化配置和 15 个历史日志块通过核对。
