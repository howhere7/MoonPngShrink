# 报告格式、状态码与预算说明

MoonPngShrink `1.0.0` 使用 **`schema_version: 2`** 的确定性 JSON 报告。所有字段在相同输入与配置下完全确定（`elapsed_ms` 为实测耗时）。

## 1. 预设策略与预算区间

| 预设 (`--preset`) | 库构造函数 | `max_candidates` | `max_work` | DEFLATE `levels` | `palette_orders` | 适用场景 |
| --- | --- | --- | --- | --- | --- | --- |
| `fast` | `Options::fast()` | `8` | `192 Mi` | `[6]` | `[AlphaFrequency]` | 本地开发与高频 CI 快速构建 |
| `default` | `Options::default()` | `24` | `768 Mi` | `[6, 9]` | `[AlphaFrequency, Encounter]` | 默认发布构建，兼顾压缩率与耗时 |
| `deep` | `Options::deep()` | `64` | `2048 Mi` | `[6, 9]` | `[AlphaFrequency, Luminance, Encounter]` | 深度离线发布压缩，探索更多调色板排序与滤波组合 |

每张图片单独计算预算。`--max-candidates` 接受 0 到 256，`--max-work` 接受非负的 64 位有符号整数。显式选项覆盖预设值，与参数顺序无关。`--no-palette` 关闭索引转换与调色板重排。零预算会先校验输入，再返回原文件。

CLI 的 `budget` 记录实际使用的上限。`max_work`、`work_used` 和 `elapsed_ms` 是十进制字符串，按整数解析后再做数值比较。`chosen` 在没有选中候选时为 `null`，选中后为仅含该候选的数组。源表示候选省略 `palette_order`。报告中的 `verified: false` 也可能表示候选未优于当前最小文件，无须解码复核。

## 2. 单文件模式 JSON 报告

命令：`moonpngshrink [--preset fast|default|deep] [--max-candidates N] [--max-work N] [--no-palette] INPUT.png OUTPUT.png`

```json
{
  "schema_version": 2,
  "preset": "fast",
  "budget": {"max_candidates": 1, "max_work": "201326592", "allow_palette": true},
  "status": "optimized",
  "reason": "smaller",
  "input_bytes": 588,
  "output_bytes": 79,
  "elapsed_ms": "16",
  "search_incomplete": true,
  "work_used": "5456",
  "chosen": [
    {"representation": "Source", "depth": 8, "filter": "Adaptive", "level": 6, "bytes": 79, "verified": true}
  ],
  "candidates": [
    {"representation": "Source", "depth": 8, "filter": "Adaptive", "level": 6, "bytes": 79, "verified": true}
  ]
}
```

### 字段说明

- `schema_version`：报告格式版本，1.0.0 为 `2`（相对 0.1.0 的 `1` 新增 `preset`、`Candidate.palette_order` 以及批量模式报告）。
- `status`：`"optimized"`（产出严格更小的合法 PNG）、`"unchanged"`（返回原字节）或 `"error"`（输入/参数/IO 错误）。
- `reason`：
  - `"smaller"`：选中严格更小且通过复核的候选。
  - `"no_savings"`：搜索完整结束，无严格更小候选，原样返回。
  - `"budget_exhausted"`：在找到严格更小候选前达到 `max_candidates` 或 `max_work` 上限，原样返回（若在耗尽前已找到更小候选，则 `status` 为 `"optimized"` 且 `search_incomplete` 为 `true`）。
  - `"metadata_policy"`：存在未知且不可安全复制的辅助块，按策略原样返回。
  - 错误原因：`"invalid_options"`、`"invalid_png"`、`"unsupported_png"`、`"resource_limit"`、`"read_error"`、`"output_exists"`、`"write_error"`、`"invalid_output_dir"`。
- `search_incomplete`：布尔值，指示搜索是否因候选数或工作量预算提前终止。

### 单文件退出码

| 退出码 | 含义 |
| --- | --- |
| `0` | 成功（`optimized` 或 `unchanged`，具体见 `status`、`reason`、`search_incomplete`） |
| `2` | 命令行参数或 `Options` 配置非法 |
| `3` | 输入 PNG 损坏或不符合规范 |
| `4` | 超出 1.0.0 支持范围（如 APNG、Adam7、16-bit）或触发资源上限 |
| `5` | 文件读取失败、输出路径已存在或原子写入失败 |

## 3. 批量目录模式 JSON 报告

命令：`moonpngshrink --batch [--preset fast|default|deep] [--report REPORT.json] INPUT_DIR OUTPUT_DIR`

```json
{
  "schema_version": 2,
  "mode": "batch",
  "preset": "default",
  "budget": {"max_candidates": 1, "max_work": "805306368", "allow_palette": true},
  "input_dir": "assets",
  "output_dir": "dist",
  "total_files": 1,
  "optimized_count": 1,
  "unchanged_count": 0,
  "skipped_count": 0,
  "error_count": 0,
  "total_input_bytes": 588,
  "total_output_bytes": 79,
  "total_saved_bytes": 509,
  "elapsed_ms": "16",
  "files": [
    {
      "path": "a.png",
      "status": "optimized",
      "reason": "smaller",
      "input_bytes": 588,
      "output_bytes": 79,
      "saved_bytes": 509,
      "elapsed_ms": "16",
      "search_incomplete": true,
      "work_used": "5456",
      "chosen": [
        {"representation": "Source", "depth": 8, "filter": "Adaptive", "level": 6, "bytes": 79, "verified": true}
      ]
    }
  ]
}
```

### 批量模式语义与退出码

- 文件按相对路径的 UTF-16 码元字典序报告，路径分隔符统一为 `/`。批量汇总中的字节数只统计本次成功写出的文件。
- `--report` 需指定输入目录外尚未占用的非 PNG 文件路径。报告已存在时返回 `output_exists`，路径与输入目录重叠或以 `.png` 结尾时返回 `invalid_report_path`。重跑时可改用新的报告名，或省略此选项并读取标准输出。
- 批处理不会跟随输入树内的符号链接。输出目录及其子目录若经过符号链接或 Windows 重解析点，路径检查会拒绝写入。
- 输入与输出目录禁止相同或互为子目录（返回退出码 `5` / `invalid_output_dir`）。
- 目标路径已存在时绝不覆盖，记录为 `status: "skipped", reason: "output_exists"`，便于中途失败后安全重跑。
- 单个文件损坏、不支持或写入失败不会中断整批处理，逐项记录为 `status: "error"`。
- 退出码：`0` 表示全部文件成功（`error_count == 0 && skipped_count == 0`）；`1` 表示批处理已完整执行但存在 `error_count > 0` 或 `skipped_count > 0`；`2` 表示参数错误；`5` 表示目录/报告路径错误。
