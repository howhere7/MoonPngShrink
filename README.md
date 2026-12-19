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

核心库支持 `native`、`js` 和 `wasm-gc`，无第三方 Mooncakes 运行时依赖。在消费项目中安装后，将 `"howhere7/moonpngshrink"` 加入 `moon.pkg` 的 `import` 块。

```sh
moon add howhere7/moonpngshrink@0.2.0
```

```moonbit
pub fn shrink_png(
  input : Bytes,
) -> @moonpngshrink.Outcome raise @moonpngshrink.PngError {
  @moonpngshrink.optimize_png(input, @moonpngshrink.Options::default())
}
```

提供三套预设预算：`Options::fast()`、`Options::default()` 与 `Options::deep()`，调用方也可自定义 `max_candidates`、`max_work`、`levels`、`allow_palette` 与 `palette_orders`（`AlphaFrequency`、`Luminance`、`Encounter`）。

## 复跑真实资源构建

在 Linux 上准备 MoonBit、Node.js 22、Python 3.12 及 C 工具链。以下命令下载固定版本的素材与对照工具，比较完整文件大小，再按 SuperTux 的资源路径构建三个发布目录。重复构建时请为 `--work` 选择新目录，避免覆盖已有文件。

```sh
python -m pip install -r bench/requirements.txt
bash bench/references.sh
for preset in fast default deep; do
  python examples/asset_pipeline/build.py \
    --optimizer _build/native/release/build/cmd/main/main.exe \
    --corpus .acceptance/corpus --preset "$preset" --work ".acceptance/build-$preset"
done
python bench/check_builds.py .acceptance
```

在 `dist_optimized/manifest.json` 可查每个文件的原始路径、来源、输入与输出 SHA-256、字节数及决策。`comparison.json` 比较直接复制与优化构建的时间和 PNG 总大小，计时不含下载及独立复核。GitHub Actions 的 `png-corpus-results` 提供逐文件对照结果、三档报告及工具链信息。

## 文档与基准

- [docs/SUPPORT.md](docs/SUPPORT.md) — 0.2.0 输入/输出支持矩阵与明确不支持范围
- [docs/LOSSLESS.md](docs/LOSSLESS.md) — 直通道 RGBA 像素语义、透明像素 RGB 保留与元数据/索引重映射契约
- [docs/REPORT.md](docs/REPORT.md) — `schema_version: 2` 单文件与批量报告字段、状态码和预设预算说明
- [原始 100 张](bench/corpus.json)和[新增 145 张](bench/release-assets.json)分别冻结。[早期基准](docs/BENCHMARKS.md)沿用当时的内部版本号。复跑当前版本后可在 `.acceptance/effect.json` 的 `cohorts` 中分别查看应用素材和 Pillow 测试图的统计结果。

## 许可证

[Apache-2.0](LICENSE).
