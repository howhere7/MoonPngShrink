# MoonPngShrink

MoonPngShrink 是一个用 MoonBit 实现的 PNG 无损优化库，附带原生命令行工具。它面向网站、文档站、游戏和桌面应用的资源维护者，支持非交错静态 8 位灰度、灰度透明、RGB、RGBA 以及 1/2/4/8 位索引 PNG，在确定性预算内比较完整输出文件体积，并在提交前重新解码做直通道 RGBA 逐像素与元数据复核。

## 命令行用法

使用 MoonBit `0.10.20+65efd5b93` 和原生 C 工具链构建：

```sh
git clone https://github.com/howhere7/MoonPngShrink.git
cd MoonPngShrink
moon build --target native --release cmd/main
```

### 单文件优化

```sh
moon run cmd/main --release -- input.png output.png
moon run cmd/main --release -- --preset fast input.png output.png
moon run cmd/main --release -- --preset deep --max-candidates 48 input.png output.png
moon run cmd/main --release -- --max-candidates 6 --max-work 40000000 input.png output.png
```

### 批量目录优化与构建集成

```sh
moon run cmd/main --release -- --batch --preset default --report dist/report.json assets dist
```

- 必须使用独立且不重叠的输出路径或目录；已存在的目标文件不会被意外覆盖（批量模式下记为 `skipped / output_exists`，便于中途失败后安全重跑）。
- 单文件与批量模式均输出确定性 `schema_version: 2` JSON 报告，详见 [docs/REPORT.md](docs/REPORT.md)。
- 可复现的资源构建流水线示例见 [examples/asset_pipeline/build.py](examples/asset_pipeline/build.py)，全部 10 个端到端示例可通过 `python examples/run_examples.py _build/native/release/build/cmd/main/main.exe` 一键复跑验证。

| 单文件退出码 | 含义 |
| --- | --- |
| `0` | 成功（`optimized` 或 `unchanged`，见 `status`、`reason`、`search_incomplete`） |
| `2` | 参数或配置非法 |
| `3` | 输入 PNG 损坏 |
| `4` | 不支持的 PNG 特性或触发资源上限 |
| `5` | 文件读取失败、输出冲突或原子写入失败 |

批量模式在全部文件成功时返回 `0`，存在跳过或单文件错误时完整输出汇总报告并返回 `1`。

## 库接口

引入 `howhere7/moonpngshrink`（支持 `native`、`js` 和 `wasm-gc` 三个后端，无第三方 Mooncakes 运行时依赖）：

```moonbit
pub fn shrink_png(
  input : Bytes,
) -> @moonpngshrink.Outcome raise @moonpngshrink.PngError {
  @moonpngshrink.optimize_png(input, @moonpngshrink.Options::default())
}
```

提供三套预设预算：`Options::fast()`、`Options::default()` 与 `Options::deep()`，调用方也可自定义 `max_candidates`、`max_work`、`levels`、`allow_palette` 与 `palette_orders`（`AlphaFrequency`、`Luminance`、`Encounter`）。

## 文档与验收证据

- [docs/SUPPORT.md](docs/SUPPORT.md) — 1.0.0 输入/输出支持矩阵与明确不支持范围
- [docs/LOSSLESS.md](docs/LOSSLESS.md) — 直通道 RGBA 像素语义、透明像素 RGB 保留与元数据/索引重映射契约
- [docs/REPORT.md](docs/REPORT.md) — `schema_version: 2` 单文件与批量报告字段、状态码和预设预算说明
- [docs/BENCHMARKS.md](docs/BENCHMARKS.md) — 100 张冻结真实语料、基线与 Oxipng 对照、0.1.0/1.0.0 及三档预设实测数据

## 许可证

[Apache-2.0](LICENSE).
