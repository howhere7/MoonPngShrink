"""Reproducible static asset build pipeline integrating MoonPngShrink --batch.

Builds a publishable dist/ directory both without optimization (baseline copy)
and with MoonPngShrink batch optimization, compares total published bytes and
build time, and emits a SHA-256 traceable dist/manifest.json.
"""
import argparse
import hashlib
import json
from pathlib import Path
import random
import shutil
import subprocess
import sys
import time

from PIL import Image, PngImagePlugin

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench"))
from acceptance import check_result, obtain


def stage_supertux(cache: Path, src: Path) -> dict:
    """Recreate the game's directory structure from pinned upstream assets."""
    samples = json.loads((ROOT / "bench/corpus.json").read_text(encoding="utf-8"))
    sources = {}
    for sample in samples:
        if sample["repo"] != "SuperTux/supertux":
            continue
        rel = Path(sample["path"])
        if rel.is_absolute() or ".." in rel.parts or rel.as_posix() in sources:
            raise ValueError(f"unsafe or duplicate asset path: {rel}")
        data = obtain(sample, cache / sample["name"], False)
        target = src / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        sources[rel.as_posix()] = {k: sample[k] for k in ("url", "license_url", "sha256")}
    if not sources:
        raise ValueError("no SuperTux assets in corpus")
    return sources


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def generate_source_assets(src_dir: Path) -> None:
    """Create a deterministic, multi-category resource tree (icons, sprites, ui, textures)."""
    for sub in ("icons", "sprites", "ui", "textures"):
        (src_dir / sub).mkdir(parents=True, exist_ok=True)

    # 1. Flat RGBA UI icon with semi-transparency and metadata
    rng = random.Random(1001)
    icon_colors = [(24, 90, 219, 255), (24, 90, 219, 128), (24, 90, 219, 0), (255, 255, 255, 255)]
    icon = Image.new("RGBA", (96, 96))
    icon.putdata(rng.choices(icon_colors, k=96 * 96))
    info = PngImagePlugin.PngInfo()
    info.add(b"pHYs", (2835).to_bytes(4, "big") * 2 + b"\x01")
    info.add_text("AssetRole", "app-icon")
    icon.save(src_dir / "icons" / "badge.png", compress_level=0, pnginfo=info)

    # 2. RGB sprite with tRNS color key
    rng2 = random.Random(1002)
    spr_colors = [(16, 185, 129), (6, 95, 70), (236, 253, 245), (0, 0, 0)]
    spr = Image.new("RGB", (128, 64))
    spr.putdata(rng2.choices(spr_colors, k=128 * 64))
    spr.save(src_dir / "sprites" / "hero.png", transparency=(0, 0, 0), compress_level=0)

    # 3. 8-bit grayscale heightmap / mask
    gray = Image.new("L", (160, 80))
    gray.putdata([((x * 3 + y * 5) & 255) for y in range(80) for x in range(160)])
    gray.save(src_dir / "textures" / "heightmap.png", compress_level=0)

    # 4. 8-bit grayscale-alpha UI shadow
    la = Image.new("LA", (128, 48))
    la.putdata([(32, (x % 4) * 85) for _ in range(48) for x in range(128)])
    la.save(src_dir / "ui" / "shadow.png", compress_level=0)

    # 5. Redundant 8-bit indexed palette asset (unused & duplicate entries -> shrinks to 2-bit)
    pal_img = Image.new("P", (120, 60))
    palette = []
    for i in range(256):
        palette.extend([(i * 17) & 255, (i * 31) & 255, (i * 53) & 255])
    pal_img.putpalette(palette)
    pal_img.putdata([3 if (x + y) % 3 == 0 else (9 if (x + y) % 3 == 1 else 25) for y in range(60) for x in range(120)])
    pal_img.save(src_dir / "ui" / "toolbar.png", compress_level=0)

    # 6. High-color screenshot-like gradient panel
    panel = Image.new("RGBA", (240, 120))
    panel.putdata([
        ((x * 255) // 240, (y * 255) // 120, ((x + y) * 255) // 360, 255)
        for y in range(120)
        for x in range(240)
    ])
    panel.save(src_dir / "ui" / "hero_panel.png", compress_level=0)


def build_raw(src_dir: Path, dist_dir: Path) -> dict:
    t0 = time.perf_counter()
    shutil.copytree(src_dir, dist_dir)
    elapsed_ms = round((time.perf_counter() - t0) * 1000, 2)
    files = sorted(p.relative_to(dist_dir).as_posix() for p in dist_dir.rglob("*.png"))
    total_bytes = sum((dist_dir / rel).stat().st_size for rel in files)
    return {
        "mode": "raw_copy",
        "total_files": len(files),
        "total_bytes": total_bytes,
        "elapsed_ms": elapsed_ms,
    }


def build_optimized(src_dir: Path, dist_dir: Path, exe: Path, preset: str, sources: dict) -> dict:
    report_path = dist_dir / "shrink-report.json"
    t0 = time.perf_counter()
    proc = subprocess.run(
        [str(exe), "--batch", "--preset", preset, "--report", str(report_path), str(src_dir), str(dist_dir)],
        capture_output=True,
        check=False,
        timeout=120,
    )
    elapsed_ms = round((time.perf_counter() - t0) * 1000, 2)
    if proc.returncode != 0:
        raise RuntimeError(f"batch optimize failed (exit {proc.returncode}): {proc.stdout.decode(errors='replace')}")
    batch_report = json.loads(report_path.read_text(encoding="utf-8"))
    if batch_report != json.loads(proc.stdout):
        raise ValueError("stdout and published report differ")
    expected = sorted(p.relative_to(src_dir).as_posix() for p in src_dir.rglob("*.png"))
    actual = sorted(p.relative_to(dist_dir).as_posix() for p in dist_dir.rglob("*.png"))
    if (actual != expected or [item["path"] for item in batch_report["files"]] != expected
            or batch_report["total_files"] != len(expected)):
        raise ValueError("source, output and ordered batch manifest paths differ")
    manifest_files = []
    for item in batch_report["files"]:
        rel = item["path"]
        out_data = (dist_dir / rel).read_bytes()
        in_data = (src_dir / rel).read_bytes()
        check_result(in_data, out_data, {"schema_version": batch_report["schema_version"], **item}, 2)
        if sources and sources[rel]["sha256"] != sha256_bytes(in_data):
            raise ValueError(f"input changed during build: {rel}")
        manifest_files.append({
            "path": rel,
            "source": sources.get(rel),
            "status": item["status"],
            "reason": item["reason"],
            "input_bytes": len(in_data),
            "output_bytes": len(out_data),
            "saved_bytes": len(in_data) - len(out_data),
            "input_sha256": sha256_bytes(in_data),
            "output_sha256": sha256_bytes(out_data),
        })
    for key in ("input_bytes", "output_bytes", "saved_bytes"):
        if sum(f[key] for f in manifest_files) != batch_report["total_" + key]:
            raise ValueError(f"batch total differs from files: {key}")
    manifest = {
        "schema_version": 2,
        "preset": preset,
        "elapsed_ms": elapsed_ms,
        "total_files": batch_report["total_files"],
        "total_input_bytes": batch_report["total_input_bytes"],
        "total_output_bytes": batch_report["total_output_bytes"],
        "total_saved_bytes": batch_report["total_saved_bytes"],
        "files": manifest_files,
    }
    (dist_dir / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return manifest


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--optimizer", type=Path, required=True)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--corpus", type=Path, help="use the frozen SuperTux assets from this cache")
    parser.add_argument("--preset", choices=("fast", "default", "deep"), default="default")
    args = parser.parse_args()

    src_dir = args.work / "src_assets"
    dist_raw = args.work / "dist_raw"
    dist_opt = args.work / "dist_optimized"
    # Always build in fresh directories. A rerun must never delete user files.
    args.work.mkdir(parents=True, exist_ok=True)
    if any(p.exists() or p.is_symlink() for p in (src_dir, dist_raw, dist_opt, args.work / "comparison.json")):
        parser.error("build outputs exist, select a fresh --work directory")
    src_dir.mkdir()
    if args.corpus:
        sources = stage_supertux(args.corpus, src_dir)
    else:
        generate_source_assets(src_dir)
        sources = {}

    raw_summary = build_raw(src_dir, dist_raw)
    opt_manifest = build_optimized(src_dir, dist_opt, args.optimizer.resolve(), args.preset, sources)
    if (raw_summary["total_bytes"] != opt_manifest["total_input_bytes"]
            or raw_summary["total_files"] != opt_manifest["total_files"]):
        raise ValueError("baseline copy differs from optimizer inputs")
    for item in opt_manifest["files"]:
        if sha256_bytes((dist_raw / item["path"]).read_bytes()) != item["input_sha256"]:
            raise ValueError(f"raw copy differs: {item['path']}")
    comparison = {
        "source": "SuperTux/supertux" if sources else "generated",
        "raw_build": raw_summary,
        "optimized_build": {
            "preset": opt_manifest["preset"],
            "total_files": opt_manifest["total_files"],
            "total_input_bytes": opt_manifest["total_input_bytes"],
            "total_output_bytes": opt_manifest["total_output_bytes"],
            "total_saved_bytes": opt_manifest["total_saved_bytes"],
            "savings_percent": round(
                100.0 * opt_manifest["total_saved_bytes"] / opt_manifest["total_input_bytes"], 2
            ),
            "elapsed_ms": opt_manifest["elapsed_ms"],
        },
        "manifest_path": "dist_optimized/manifest.json",
    }
    (args.work / "comparison.json").write_text(json.dumps(comparison, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(comparison, indent=2))


if __name__ == "__main__":
    main()
