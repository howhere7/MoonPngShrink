# 1.0.0 终验语料与基准测试报告

本文档记录 MoonPngShrink `1.0.0` 在 **100 张冻结真实开源素材** 上的独立像素/元数据验证结果、相对固定基线的压缩收益、与 `0.1.0` 及 Oxipng `10.2.1` 的对照数据，以及 `fast` / `default` / `deep` 三档预设的体积与耗时权衡。

## 1. 冻结语料构成（100 张真实素材）

完整样本清单、上游 commit URL、许可证、入选理由与 SHA-256 固化于 [`bench/corpus.json`](../bench/corpus.json)。

### 按素材来源分布（6 个独立开源项目）

| 上游仓库 | 固定版本 / Commit | 许可证 | 样本数 |
| --- | --- | --- | --- |
| `godotengine/godot-design` | `5a20962ba50c9ba77fc7a7cf07ba827739b39cf3` | CC-BY-4.0 | 24 |
| `SuperTux/supertux` | 见 `bench/corpus.json` | GPL-3.0 | 24 |
| `python-pillow/Pillow` | `10.4.0` | MIT-CMU | 22 |
| `twitter/twemoji` | `7a3dad4a4da30497093dab22eafba135f02308e1` | CC-BY-4.0 | 18 |
| `LibreSprite/LibreSprite` | 见 `bench/corpus.json` | GPL-2.0 | 11 |
| `libretro/retroarch-assets` | 见 `bench/corpus.json` | CC-BY-4.0 | 1 |
| **合计** | — | — | **100** |

### 按颜色类型与位深分布（覆盖全部 5 种受支持类型）

| 颜色类型 | 位深 | 样本数 | 优化张数 | 输入总字节 | 1.0.0 (`default`) 输出字节 | 节省比例 |
| --- | --- | --- | --- | --- | --- | --- |
| 0 — Grayscale | 8-bit | 12 | 12 | 23,430 | 17,697 | **-24.47%** |
| 2 — RGB | 8-bit | 1 | 0 | 5,641,604 | 5,641,604 | 0.00% |
| 3 — Indexed | 1 / 4 / 8-bit (3 / 5 / 18) | 26 | 2 | 25,420 | 25,417 | -0.01% |
| 4 — Grayscale + Alpha | 8-bit | 2 | 2 | 3,197 | 2,611 | **-18.33%** |
| 6 — RGBA | 8-bit | 59 | 52 | 7,851,874 | 7,464,731 | **-4.93%** |
| **全组总计** | — | **100** | **68** | **13,545,525** | **13,152,060** | **-2.90%** |

> 说明：18 张来自 `twitter/twemoji` 的 8 位索引 PNG 属于已深度预优化的发布图标，优化器按无损契约保留原文件（`unchanged`），全组 100 张零体积回退、零失败。

## 2. 独立校验与对照口径

- **独立像素与元数据校验**：全部 100 张输出均经 `bench/acceptance.py` 使用 **Pillow `10.4.0`**（zlib `1.2.13`）独立解码，逐像素比对直通道 RGBA（含透明像素的隐藏 RGB），并校验所有保留块的内容、顺序、IDAT 前后位置以及索引重映射块（`sBIT`、`bKGD`、`hIST`）的语义等价性。**100/100 全部通过**。
- **固定主基线**：对 8 位 RGB/RGBA 使用固定版本 MoonPNG Guard（`d2c09c7a088eff6a4e26bd02dc35774d8466e374`）单次默认重编码与原图中较小者；对灰度/灰度透明/索引 PNG 使用 Pillow `10.4.0` 单次默认重编码与原图中较小者。
- **补充对照**：Pillow `10.4.0` 全组默认重编码（同取合格结果与原图较小者）与 **Oxipng `10.2.1`**（`-q -o 2`）。

## 3. 全组与子集体积对比（1.0.0 `default`）

| 指标 | 原始输入 | 固定主基线 | Pillow 默认对照 | MoonPngShrink 1.0.0 (`default`) | 相对主基线节省 |
| --- | --- | --- | --- | --- | --- |
| 全组 100 张总字节 | 13,545,525 | 13,545,518 | 13,529,493 | **13,152,060** | **-393,458 (-2.90%)** |
| 初验 30 张子集（与 0.1.0 同口径） | 10,205,052 | 10,205,052 | 10,191,840 | **9,912,015** | **-293,037 (-2.87%)** |
| 100 张 `flat/icon` 子集（62 张，含 18 张预压缩 Twemoji） | 180,484 | 180,477 | 180,168 | **177,472** | -3,005 (-1.67%) |
| 严格小于主基线的张数 | — | — | — | **68 / 100** | 达标（门槛 ≥ 12） |

- **与初验 0.1.0 对照**：在相同的 30 张初验子集上，0.1.0 输出合计 `9,912,021` 字节，1.0.0 输出合计 `9,912,015` 字节（借助 `AlphaFrequency` 调色板排序缩短 `tRNS` 块，进一步减少 6 字节，且初验 18 张平色/图标子集继续满足 ≥ 3% 的降幅）。
- **与 Oxipng 10.2.1 (`-o 2`) 可比口径对照**：100 张中有 **62 张**的 Oxipng 输出满足相同的像素与元数据保留口径，Oxipng 合计 `6,442,690` 字节（11.71 s），MoonPngShrink 1.0.0 合计 `6,524,511` 字节（差距约 1.27%）；其余 38 张因 Oxipng 修改或移除了受保留元数据块而不具直接可比性，逐文件单列于 `.acceptance/effect-v1-default.json`。

## 4. `fast` / `default` / `deep` 三档预设实测对比（100 张批量模式）

| 预设 | `max_candidates` | `max_work` | 优化张数 | 总输出字节 | 相对输入节省 | 100 张批处理总耗时 |
| --- | --- | --- | --- | --- | --- | --- |
| `fast` | 8 | 192 Mi | 63 / 100 | 13,346,427 | -199,098 (-1.47%) | **62.66 s** |
| `default` | 24 | 768 Mi | 68 / 100 | 13,152,060 | -393,465 (-2.90%) | 313.51 s |
| `deep` | 64 | 2048 Mi | 68 / 100 | 13,152,060 | -393,465 (-2.90%) | 366.64 s |

## 5. 复跑命令

```sh
# 1. 构建 release 原生 CLI
moon build --target native --release cmd/main

# 2. 运行 100 张冻结语料完整验收与外部对照（Linux/CI）
bash bench/references.sh

# 3. 本地批处理三档预设对比
_build/native/release/build/cmd/main/main.exe --batch --preset fast --report .acceptance/batch-fast.json .acceptance/corpus .acceptance/batch-fast
_build/native/release/build/cmd/main/main.exe --batch --preset default --report .acceptance/batch-default.json .acceptance/corpus .acceptance/batch-default
_build/native/release/build/cmd/main/main.exe --batch --preset deep --report .acceptance/batch-deep.json .acceptance/corpus .acceptance/batch-deep

# 4. 运行全部 10 个端到端示例（含真实构建集成流水线）
python examples/run_examples.py _build/native/release/build/cmd/main/main.exe
```
