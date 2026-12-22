# MoonPngShrink

MoonPngShrink 是一个用 MoonBit 实现的 PNG 无损优化库，附带原生命令行工具。它面向网站、文档站、游戏和桌面应用的资源维护者，支持非交错静态 8 位灰度、灰度透明、RGB、RGBA 以及 1/2/4/8 位索引 PNG。优化器在确定性预算内比较完整文件体积，仅提交严格更小且重新解码通过直通道 RGBA（含透明像素隐藏 RGB）与元数据复核的候选；否则原样返回输入字节。

- **当前版本**：`0.2.1`（历史已发布版本：[0.2.0](https://mooncakes.io/docs/howhere7/moonpngshrink@0.2.0)、[0.1.0](https://mooncakes.io/docs/howhere7/moonpngshrink@0.1.0)）
- **支持后端**：核心库支持 `native`、`js` 与 `wasm-gc`；批量与单文件 CLI 使用 `native`
- **最新 CI**：[`7413ec1` / Run #50491859463](https://github.com/howhere7/MoonPngShrink/actions/runs/50491859463)（`quality` 与 `corpus` 作业均通过）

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
moon run cmd/main --release -- --max-candidates 6 --max-work 40000000 --no-palette input.png output.png
```

### 批量目录优化与构建集成

```sh
moon run cmd/main --release -- --batch --preset default --report dist/report.json assets dist
```

- 输入与输出目录禁止重叠，拒绝输出路径经过符号链接或 Windows 重解析点；`--report` 会预检路径冲突并拒绝指向输入目录内或 `.png` 文件。
- 已存在的目标文件不会被覆盖（批量模式下记为 `skipped / output_exists`），便于中途失败后安全重跑。
- 递归扫描按相对路径 UTF-16 码元字典序输出，兼容 Unicode 路径与特殊文件名，并在单文件错误时继续处理其余文件。
- 单文件与批量模式均输出确定性 `schema_version: 2` JSON 报告（含实际生效的 `budget` 与每文件决策），详见 [docs/REPORT.md](docs/REPORT.md)。
- 全部 10 个端到端示例可通过 `python examples/run_examples.py _build/native/release/build/cmd/main/main.exe` 一键复跑；真实资源构建脚本见 [examples/asset_pipeline/build.py](examples/asset_pipeline/build.py)。

| 单文件退出码 | 含义 |
| --- | --- |
| `0` | 成功（`optimized` 或 `unchanged`，具体见 `status`、`reason`、`search_incomplete`） |
| `2` | 参数或预算配置非法（在任何文件 IO 前校验） |
| `3` | 输入 PNG 损坏或不符合规范 |
| `4` | 不支持的 PNG 特性（APNG、Adam7、16-bit、1/2/4-bit 灰度、未知关键块）或触发资源上限 |
| `5` | 文件读取失败、输出/报告路径冲突或原子写入失败 |

批量模式在全部文件成功时返回 `0`，存在跳过或单文件错误时完整输出汇总报告并返回 `1`。

## 库接口

核心库支持 `native`、`js` 和 `wasm-gc`，无第三方 Mooncakes 运行时依赖。在消费项目中安装后，将 `"howhere7/moonpngshrink"` 加入 `moon.pkg` 的 `import` 块。

```sh
moon add howhere7/moonpngshrink@0.2.1
```

```moonbit
pub fn shrink_png(
  input : Bytes,
) -> @moonpngshrink.Outcome raise @moonpngshrink.PngError {
  @moonpngshrink.optimize_png(input, @moonpngshrink.Options::default())
}
```

提供三套预设预算：`Options::fast()`、`Options::default()` 与 `Options::deep()`，支持自定义 `max_candidates`（0–256）、`max_work`、`levels`（1–9）、`allow_palette` 与 `palette_orders`（`AlphaFrequency`、`Luminance`、`Encounter`）。

## 已验证结果与复跑

在 `7413ec1` 的 Ubuntu GitHub Actions CI（[Run #50491859463](https://github.com/howhere7/MoonPngShrink/actions/runs/50491859463)）中完成以下校验：

- **自动化测试**：`native`、`js`、`wasm-gc` 各通过 **175 / 175** 个 MoonBit 用例（含 96 个畸形/边界用例）；`bench/smoke.py` 通过 **24 / 24** 个 CLI 端到端用例；`examples/run_examples.py` 通过 **10 / 10** 个示例；`bench/consumer.py` 在干净工作区完成 `0.2.0` 本地包三端消费验证（含压缩与回退）。
- **245 张冻结语料**（223 张来自 6 个开源项目的应用素材 + 22 张 Pillow 测试图，覆盖全部 5 种受支持颜色类型及 1/2/4/8 位索引，`Pillow 10.4.0` 独立逐像素与元数据核验 245/245 通过）：
  - **全组 245 张**：相对固定主基线 `13,968,617` → **`13,560,100`** 字节（**-2.92%**，152 张严格更小）；平色/图标 189 张 `374,148` → **`356,138`**（**-4.81%**）。
  - **223 张应用素材**：`13,932,903` → **`13,530,701`** 字节（**-2.89%**，136 张严格更小）；平色/图标 181 张 `365,061` → **`347,047`**（**-4.93%**）。
  - **初验 30 张回归子集**：相对 `0.1.0`（`9,912,021` 字节）进一步降至 **`9,911,882`** 字节（-139 字节，28/30 优于主基线）；18 张平色/图标 `63,607` → **`61,397`**（**-3.47%**）。
  - **Oxipng 10.2.1 (`-o 2`) 可比口径**：206/245 张符合相同元数据保留口径，Oxipng `6,825,579` 字节（10.91 s），MoonPngShrink `6,914,863` 字节（24.81 s，差约 1.31%）。
- **SuperTux 24 文件真实资源树构建**：直接复制 `147,585` 字节；`fast` 为 `146,308`（-0.87%，71 ms）、`default` 为 `145,927`（-1.12%，166 ms）、`deep` 为 `145,927`（-1.12%，310 ms）。

### 复跑真实资源构建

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

在 `dist_optimized/manifest.json` 可查每个文件的原始路径、来源、输入与输出 SHA-256、字节数及决策；`comparison.json` 比较直接复制与优化构建的时间和 PNG 总大小。GitHub Actions 的 `png-corpus-results` artifact 保留逐文件对照结果、三档报告及工具链信息。

## 依赖、参考与素材归属

- **原创与运行时依赖**：核心优化流程（解析、滤波、精确调色板、索引重优化与元数据映射、预算搜索、内部复核）基于 [W3C PNG 第三版规范](https://www.w3.org/TR/png-3/) 用 MoonBit 独立实现；运行时仅复用 `moonbitlang/core`（Apache-2.0，含通过 `allow-experimental-packages` 引入的 `compress/zlib`），无第三方 Mooncakes 依赖。native 平台文件 IO、目录遍历、符号链接校验、原子落盘与计时位于 `cmd/main/files.c`。
- **外部对照工具（未打包进库）**：主基线使用 [MoonPNG Guard](https://github.com/cn-cheems/moonpng/tree/d2c09c7a088eff6a4e26bd02dc35774d8466e374)（8 位 RGB/RGBA 单次默认重编码）；独立校验与灰度/索引默认基线使用 [Pillow 10.4.0](https://github.com/python-pillow/Pillow/tree/10.4.0)；外部优化对照使用 [Oxipng 10.2.1](https://github.com/oxipng/oxipng/releases/tag/v10.2.1)。
- **冻结素材清单**：[原始 100 张](bench/corpus.json)和[新增 145 张](bench/release-assets.json)均逐文件记录上游仓库、固定提交、URL、许可证、入选理由与 SHA-256，复跑时从上游拉取校验，不直接随包分发第三方素材。

## 文档

- [docs/SUPPORT.md](docs/SUPPORT.md) — `0.2.1` 输入/输出支持矩阵与明确不支持范围
- [docs/LOSSLESS.md](docs/LOSSLESS.md) — 直通道 RGBA 像素语义、透明像素 RGB 保留与元数据/索引重映射契约
- [docs/REPORT.md](docs/REPORT.md) — `schema_version: 2` 单文件与批量报告字段、状态码和预设预算说明
- [docs/BENCHMARKS.md](docs/BENCHMARKS.md) — 早期内部 `1.0.0` 编号的 100 张基线报告（留作历史记录，当前 245 张结果以上方 CI artifact 为准）

## 许可证

[Apache-2.0](LICENSE)。
