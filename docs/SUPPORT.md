# MoonPngShrink 1.0.0 支持矩阵

本文档定义 MoonPngShrink `1.0.0` 的输入格式、输出表示、元数据策略、目标后端与明确不支持项。

## 1. 输入 PNG 支持矩阵

| 颜色类型 (IHDR) | 位深 | 交错 | `tRNS` 透明度 | 1.0.0 支持状态 |
| --- | --- | --- | --- | --- |
| 0 — Grayscale（灰度） | 8-bit | 非交错 (0) | 2 字节灰度透明色键 | **支持** |
| 2 — Truecolor（RGB） | 8-bit | 非交错 (0) | 6 字节 RGB 透明色键 | **支持** |
| 3 — Indexed-color（索引） | 1 / 2 / 4 / 8-bit | 非交错 (0) | `1..PLTE` 项 alpha 表 | **支持** |
| 4 — Grayscale + Alpha（灰度透明） | 8-bit | 非交错 (0) | 规范禁止 | **支持** |
| 6 — Truecolor + Alpha（RGBA） | 8-bit | 非交错 (0) | 规范禁止 | **支持** |

## 2. 明确不支持的输入（返回 `unsupported_png` / 退出码 4）

以下合法或扩展 PNG 特性不在 1.0.0 计划范围内，遇到时显式返回 `UnsupportedPng`（CLI 退出码 `4`），不改写文件：

- **APNG 动画**（含 `acTL`、`fcTL`、`fdAT` 块）
- **Adam7 交错**（`IHDR` interlace = 1）
- **16-bit 通道深度**（灰度 16-bit、RGB 16-bit、灰度透明 16-bit、RGBA 16-bit）
- **1 / 2 / 4-bit 灰度**（颜色类型 0 且位深 < 8）
- **未知关键块**（chunk type 第 1 字节为大写且非标准关键块）
- **其他图像格式**（JPEG、WebP、AVIF 等返回 `invalid_png`）

## 3. 输出表示与优化策略

- **源表示重压缩（`Source`）**：对所有受支持颜色类型保持原颜色类型、位深和调色板，枚举 5 种固定行滤波（`NoneFilter`、`Sub`、`Up`、`Average`、`Paeth`）与逐行 `Adaptive` 滤波及 DEFLATE 压缩档位。
- **精确索引色转换（`Indexed`）**：当非索引输入的唯一直通道 RGBA 元组 ≤ 256 且元数据允许时，按表项数自动打包为 1/2/4/8 位索引 PNG，支持 `AlphaFrequency`、`Luminance`、`Encounter` 三种确定性调色板排序。
- **已有索引 PNG 再优化（`Indexed`）**：删除未引用表项、合并完全相同的 `(R, G, B, A)` 表项、按精简后条目数收缩位深（如 8→4/2/1 位）、裁剪 `tRNS` 尾部不透明 `0xFF`，并在规范允许范围内无损重映射 `bKGD` 与 `hIST`。
- **绝不做有损操作**：不做调色板量化、颜色空间转换或为换取体积而剥离受保留元数据。

## 4. 目标后端与 CLI

| 组件 | `native` | `js` | `wasm-gc` |
| --- | --- | --- | --- |
| 核心库 `howhere7/moonpngshrink` | **支持并验证** | **支持并验证** | **支持并验证** |
| 单文件与批量目录 CLI (`cmd/main`) | **支持并验证** | 不适用 | 不适用 |

## 5. 默认资源上限（`Limits::default()`）

- `max_input_bytes`: `64 MiB`（`67,108,864` 字节）
- `max_pixels`: `12 Mi` 像素（`12,582,912`）
- `max_inflated_bytes`: `64 MiB`（`67,108,864` 字节）
- `max_chunks`: `4,096` 个块
