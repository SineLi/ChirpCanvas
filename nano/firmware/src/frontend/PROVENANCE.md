# 前处理源码溯源

本目录四个文件从推理归档逐字节复制（2026-12-01，SHA-256 复核一致），是冻结基线 B0-p100 的已验证定点前处理，不做任何修改：

| 文件 | SHA-256 | 归档源 |
| --- | --- | --- |
| `integer_frontend.c` | `162d581c8a7baa3c8e3db3092e0882009cdff3fa1986f3ab85cbb40dc8fabcc1` | `business_baseline_archive_20261106/rv1103_takeover_20261028/business/integer_frontend.c` |
| `integer_frontend.h` | `dffd5f1950c6e1f43eac800df2f8ef71efa7209e11066b5cbd3176982a59b4a8` | 同目录 `integer_frontend.h` |
| `frontend_quant.h` | `b6f7d7fa7ce422a49462f5e0839e5a9190209be6ea76dbddaf4d9b82541fa89d` | 同目录 `frontend_quant.h` |
| `integer_frontend_tables.h` | `8fe91a6e1eebf07f50c052fa7adc568e796c2148cf9c311758cd25a7af3a23d4` | 同目录 `integer_frontend_tables.h` |

合同（与归档交接一致）：

- 输入 PCM：32000 Hz、单声道、Q23 int32（PCM16 左移 8 位），每窗 96000 样本 = 3 秒；步长 3 秒。
- 输出：188832 字节 INT8 NCHW `[1,3,224,281]`，供 RKNN adapter 以 `pass_through=1` 散排进 native 布局。
- `frontend_quant.h` 的 gain/offset 整数随模型发布，离线计算，不得现场重推。
- 运行时无浮点运算；workspace 约 1.06 MiB（`birdnet_frontend_workspace_bytes()`），单实例不可重入。
- 主机测试只验证确定性、尺寸与 Q23 拒收；不声称板端数值一致（strict32 已知不通过，见归档）。

若归档基线变更，须重新复制并更新本表哈希；禁止手改这四个文件。
