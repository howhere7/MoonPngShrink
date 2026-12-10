# 报告格式、状态码与预算说明

MoonPngShrink `1.0.0` 使用 **`schema_version: 2`** 的确定性 JSON 报告。所有字段在相同输入与配置下完全确定（`elapsed_ms` 为实测耗时）。

## 1. 预设策略与预算区间

| 预设 (`--preset`) | 库构造函数 | `max_candidates` | `max_work` | DEFLATE `levels` | `palette_orders` | 适用场景 |
| --- | --- | --- | --- | --- | --- | --- |
| `fast` | `Options::fast()` | `8` | `192 Mi` | `[6]` | `[AlphaFrequency]` | 本地开发与高频 CI 快速构建 |
| `default` | `Options::default()` | `24` | `768 Mi` | `[6, 9]` | `[AlphaFrequency, Encounter]` | 默认发布构建，兼顾压缩率与耗时 |
| `deep` | `Options::deep()` | `64` | `2048 Mi` | `[6, 9]` | `[AlphaFrequency, Luminance, Encounter]` | 深度离线发布压缩，探索更多调色板排序与滤波组合 |

## 2. 单文件模式 JSON 报告

命令：`moonpngshrink [--preset fast|default|deep] [--max-candidates N] [--max-work N] [--no-palette] INPUT.png OUTPUT.png`

```json
{
  "schema_version": 2,
  "preset": "default",
  "status": "optimized",
  "reason": "smaller",
  "input_bytes": 12048,
  "output_bytes": 4120,
  "elapsed_ms": 14,
  "search_incomplete": false,
  "work_used": 9821040,
  "chosen": {
    "representation": "Indexed",
    "depth": 2,
    "filter": "Paeth",
    "level": 9,
    "palette_order": "AlphaFrequency",
    "bytes": 4120,
    "verified": true
  },
  "candidates": [ ... ]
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
  "input_dir": "assets",
  "output_dir": "dist",
  "total_files": 4,
  "optimized_count": 2,
  "unchanged_count": 0,
  "skipped_count": 1,
  "error_count": 1,
  "total_input_bytes": 54321,
  "total_output_bytes": 32100,
  "total_saved_bytes": 22221,
  "elapsed_ms": 85,
  "files": [
    {
      "path": "icons/badge.png",
      "status": "optimized",
      "reason": "smaller",
      "input_bytes": 36995,
      "output_bytes": 18100,
      "saved_bytes": 18895,
      "elapsed_ms": 12,
      "search_incomplete": false,
      "work_used": 2104320,
      "chosen": { ... }
    },
    {
      "path": "icons/existing.png",
      "status": "skipped",
      "reason": "output_exists",
      "detail": "output path already exists",
      "elapsed_ms": 1
    },
    {
      "path": "ui/broken.png",
      "status": "error",
      "reason": "invalid_png",
      "detail": "truncated chunk envelope",
      "elapsed_ms": 0
    }
  ]
}
```

### 批量模式语义与退出码

- 文件按相对路径字典序确定性遍历与报告。
- 输入与输出目录禁止相同或互为子目录（返回退出码 `5` / `invalid_output_dir`）。
- 目标路径已存在时绝不覆盖，记录为 `status: "skipped", reason: "output_exists"`，便于中途失败后安全重跑。
- 单个文件损坏、不支持或写入失败不会中断整批处理，逐项记录为 `status: "error"`。
- 退出码：`0` 表示全部文件成功（`error_count == 0 && skipped_count == 0`）；`1` 表示批处理已完整执行但存在 `error_count > 0` 或 `skipped_count > 0`；`2` 表示参数错误；`5` 表示目录/报告路径错误。
