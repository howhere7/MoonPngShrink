"""Run and verify all 10 end-to-end MoonPngShrink 1.0.0 examples."""
import argparse
import json
from pathlib import Path
import random
import struct
import subprocess
import sys
import tempfile
import zlib

from PIL import Image, PngImagePlugin

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "bench"))
from acceptance import chunks, verify  # noqa: E402


def make_chunk(tag: bytes, payload: bytes) -> bytes:
    crc = zlib.crc32(tag + payload) & 0xFFFFFFFF
    return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", crc)


def run_cli(exe: Path, *args, expected_code: int = 0) -> dict:
    proc = subprocess.run([str(exe), *[str(a) for a in args]], capture_output=True, check=False, timeout=60)
    if proc.returncode != expected_code:
        raise AssertionError(
            f"CLI exited {proc.returncode} (expected {expected_code}): "
            f"{proc.stdout.decode(errors='replace')} {proc.stderr.decode(errors='replace')}"
        )
    return json.loads(proc.stdout.decode("utf-8"))


def example_01_screenshot_recompress(exe: Path, work: Path) -> dict:
    """Example 1: Multi-strategy search on a realistic UI screenshot."""
    src = work / "01_screenshot.png"
    out = work / "01_screenshot.out.png"
    w, h = 320, 180
    img = Image.new("RGB", (w, h))
    px = []
    for y in range(h):
        for x in range(w):
            if y < 24:
                px.append((30, 41, 59))
            elif x < 72:
                px.append((241, 245, 249))
            else:
                px.append(((x * 255) // w, (y * 255) // h, ((x + y) * 180) // (w + h)))
    img.putdata(px)
    img.save(src, compress_level=0)
    rep = run_cli(exe, src, out)
    verify(src.read_bytes(), out.read_bytes())
    assert rep["status"] == "optimized"
    return {"example": "01_screenshot_recompress", "input_bytes": rep["input_bytes"], "output_bytes": rep["output_bytes"], "candidates": len(rep["candidates"])}


def example_02_transparent_to_palette(exe: Path, work: Path) -> dict:
    """Example 2: Convert low-color transparent RGBA asset to exact indexed PNG."""
    src = work / "02_transparent.png"
    out = work / "02_transparent.out.png"
    rng = random.Random(2026)
    colors = [(10, 20, 30, 0), (10, 20, 30, 128), (50, 140, 220, 255), (255, 255, 255, 200)]
    img = Image.new("RGBA", (128, 64))
    img.putdata(rng.choices(colors, k=128 * 64))
    img.save(src, compress_level=0)
    rep = run_cli(exe, src, out)
    verify(src.read_bytes(), out.read_bytes())
    assert chunks(out.read_bytes())[0][1][9] == 3
    return {"example": "02_transparent_to_palette", "input_bytes": rep["input_bytes"], "output_bytes": rep["output_bytes"], "color_type_out": 3}


def example_03_same_rgb_distinct_alpha(exe: Path, work: Path) -> dict:
    """Example 3: Split identical RGB with different alpha values into separate palette entries."""
    src = work / "03_same_rgb.png"
    out = work / "03_same_rgb.out.png"
    rng = random.Random(3030)
    colors = [(61, 29, 13, 0), (61, 29, 13, 85), (61, 29, 13, 170), (61, 29, 13, 255)]
    img = Image.new("RGBA", (120, 60))
    img.putdata(rng.choices(colors, k=120 * 60))
    img.save(src, compress_level=0)
    rep = run_cli(exe, src, out)
    verify(src.read_bytes(), out.read_bytes())
    with Image.open(out) as decoded:
        alphas = {p[3] for _, p in decoded.convert("RGBA").getcolors(8) if p[:3] == (61, 29, 13)}
    assert alphas == {0, 85, 170, 255}
    return {"example": "03_same_rgb_distinct_alpha", "input_bytes": rep["input_bytes"], "output_bytes": rep["output_bytes"], "distinct_alphas": sorted(alphas)}


def example_04_metadata_and_fallback(exe: Path, work: Path) -> dict:
    """Example 4: Preserve gAMA/pHYs/tEXt metadata, and fall back on unsafe private chunk."""
    src_safe = work / "04_meta_safe.png"
    out_safe = work / "04_meta_safe.out.png"
    info = PngImagePlugin.PngInfo()
    info.add(b"gAMA", (45455).to_bytes(4, "big"))
    info.add(b"pHYs", (2835).to_bytes(4, "big") * 2 + b"\x01")
    info.add_text("Copyright", "MoonPngShrink Example")
    img = Image.new("RGBA", (80, 40), (12, 34, 56, 200))
    img.save(src_safe, compress_level=0, pnginfo=info)
    rep_safe = run_cli(exe, src_safe, out_safe)
    verify(src_safe.read_bytes(), out_safe.read_bytes())
    assert rep_safe["status"] == "optimized"

    src_unsafe = work / "04_meta_unsafe.png"
    out_unsafe = work / "04_meta_unsafe.out.png"
    unsafe_info = PngImagePlugin.PngInfo()
    unsafe_info.add(b"vpAG", b"unsafe-private")
    img.save(src_unsafe, compress_level=0, pnginfo=unsafe_info)
    rep_unsafe = run_cli(exe, src_unsafe, out_unsafe)
    assert rep_unsafe["reason"] == "metadata_policy"
    assert out_unsafe.read_bytes() == src_unsafe.read_bytes()
    return {"example": "04_metadata_and_fallback", "safe_status": rep_safe["status"], "unsafe_reason": rep_unsafe["reason"]}


def example_05_library_and_cli_errors(exe: Path, work: Path) -> dict:
    """Example 5: Distinguish invalid input, unsupported input, and budget exhaustion."""
    bad = work / "05_bad.png"
    bad.write_bytes(b"\x89PNG\r\n\x1a\ncorrupt")
    rep_bad = run_cli(exe, bad, work / "05_bad.out.png", expected_code=3)
    assert rep_bad["reason"] == "invalid_png"

    hdr16 = work / "05_16bit.png"
    Image.new("I;16", (4, 4)).save(hdr16)
    rep_unsup = run_cli(exe, hdr16, work / "05_16bit.out.png", expected_code=4)
    assert rep_unsup["reason"] == "unsupported_png"

    ok_src = work / "05_ok.png"
    ok_out = work / "05_ok.out.png"
    Image.new("RGB", (32, 32), (10, 20, 30)).save(ok_src, compress_level=0)
    rep_budget = run_cli(exe, "--max-candidates", "0", ok_src, ok_out, expected_code=0)
    assert rep_budget["reason"] == "budget_exhausted"
    assert ok_out.read_bytes() == ok_src.read_bytes()
    return {"example": "05_library_and_cli_errors", "invalid": rep_bad["reason"], "unsupported": rep_unsup["reason"], "budget": rep_budget["reason"]}


def example_06_indexed_reoptimize(exe: Path, work: Path) -> dict:
    """Example 6: Re-optimize indexed PNG (drop unused, dedupe RGBA, shrink 8-bit->1-bit, remap bKGD/hIST)."""
    src = work / "06_indexed.png"
    out = work / "06_indexed.out.png"
    w, h = 64, 32
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 3, 0, 0, 0)
    # 6 palette entries: 0 & 2 duplicate (10,20,30); 1 & 4 unused; 3 & 5 duplicate (200,210,220)
    plte = bytes([10, 20, 30, 99, 99, 99, 10, 20, 30, 200, 210, 220, 88, 88, 88, 200, 210, 220])
    bkgd = bytes([5])  # points to (200,210,220)
    hist = struct.pack(">6H", 100, 0, 200, 50, 0, 75)
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        for x in range(w):
            raw.append(0 if (x + y) % 4 == 0 else (2 if (x + y) % 4 == 1 else (3 if (x + y) % 4 == 2 else 5)))
    png = (
        b"\x89PNG\r\n\x1a\n"
        + make_chunk(b"IHDR", ihdr)
        + make_chunk(b"PLTE", plte)
        + make_chunk(b"bKGD", bkgd)
        + make_chunk(b"hIST", hist)
        + make_chunk(b"IDAT", zlib.compress(bytes(raw), 0))
        + make_chunk(b"IEND", b"")
    )
    src.write_bytes(png)
    rep = run_cli(exe, src, out)
    verify(src.read_bytes(), out.read_bytes())
    out_depth = chunks(out.read_bytes())[0][1][8]
    assert out_depth == 1
    return {"example": "06_indexed_reoptimize", "input_bytes": rep["input_bytes"], "output_bytes": rep["output_bytes"], "bit_depth_out": out_depth}


def example_07_grayscale_and_la(exe: Path, work: Path) -> dict:
    """Example 7: Optimize 8-bit grayscale+tRNS and 8-bit grayscale-alpha."""
    src_g = work / "07_gray.png"
    out_g = work / "07_gray.out.png"
    g = Image.new("L", (96, 48))
    g.putdata([42 if (x + y) % 2 == 0 else 210 for y in range(48) for x in range(96)])
    g.save(src_g, transparency=42, compress_level=0)
    rep_g = run_cli(exe, src_g, out_g)
    verify(src_g.read_bytes(), out_g.read_bytes())

    src_la = work / "07_la.png"
    out_la = work / "07_la.out.png"
    la = Image.new("LA", (96, 48))
    la.putdata([(100, (x % 4) * 85) for _ in range(48) for x in range(96)])
    la.save(src_la, compress_level=0)
    rep_la = run_cli(exe, src_la, out_la)
    verify(src_la.read_bytes(), out_la.read_bytes())
    return {"example": "07_grayscale_and_la", "gray_saved": rep_g["input_bytes"] - rep_g["output_bytes"], "la_saved": rep_la["input_bytes"] - rep_la["output_bytes"]}


def example_08_budget_presets_compare(exe: Path, work: Path) -> dict:
    """Example 8: Compare fast, default, and deep presets on the same multi-color asset."""
    src = work / "08_presets.png"
    rng = random.Random(8080)
    palette = [(i * 15, (255 - i * 15), (i * 37) & 255, 128 if i % 4 == 0 else 255) for i in range(16)]
    img = Image.new("RGBA", (160, 80))
    img.putdata(rng.choices(palette, k=160 * 80))
    img.save(src, compress_level=0)
    results = {}
    for preset in ("fast", "default", "deep"):
        out = work / f"08_presets_{preset}.png"
        rep = run_cli(exe, "--preset", preset, src, out)
        verify(src.read_bytes(), out.read_bytes())
        results[preset] = {
            "output_bytes": rep["output_bytes"],
            "candidates": len(rep["candidates"]),
            "work_used": rep["work_used"],
            "elapsed_ms": rep["elapsed_ms"],
        }
    assert results["deep"]["output_bytes"] <= results["fast"]["output_bytes"]
    return {"example": "08_budget_presets_compare", "presets": results}


def example_09_batch_and_resume(exe: Path, work: Path) -> dict:
    """Example 9: Batch directory optimization with conflict protection and partial-failure resume."""
    in_dir = work / "09_in"
    out_dir = work / "09_out"
    (in_dir / "a").mkdir(parents=True)
    (in_dir / "b").mkdir(parents=True)
    Image.new("RGBA", (64, 32), (10, 120, 220, 180)).save(in_dir / "a" / "one.png", compress_level=0)
    Image.new("L", (64, 32), 128).save(in_dir / "b" / "two.png", compress_level=0)
    (in_dir / "b" / "corrupt.png").write_bytes(b"not-a-png")

    rep1 = run_cli(exe, "--batch", in_dir, out_dir, expected_code=1)
    assert rep1["optimized_count"] == 2 and rep1["error_count"] == 1
    first_bytes = (out_dir / "a" / "one.png").read_bytes()

    # Simulate partial failure recovery: delete one output and fix corrupt input
    (out_dir / "b" / "two.png").unlink()
    (in_dir / "b" / "corrupt.png").unlink()
    rep2 = run_cli(exe, "--batch", in_dir, out_dir, expected_code=1)
    assert rep2["skipped_count"] == 1 and rep2["optimized_count"] == 1
    assert (out_dir / "a" / "one.png").read_bytes() == first_bytes
    return {"example": "09_batch_and_resume", "run1_errors": rep1["error_count"], "run2_skipped": rep2["skipped_count"], "run2_optimized": rep2["optimized_count"]}


def example_10_asset_pipeline_build(exe: Path, work: Path) -> dict:
    """Example 10: Real build pipeline integration comparing raw vs optimized release directories."""
    pipeline_work = work / "10_pipeline"
    proc = subprocess.run(
        [sys.executable, str(ROOT / "examples" / "asset_pipeline" / "build.py"), "--optimizer", str(exe), "--work", str(pipeline_work)],
        capture_output=True,
        check=True,
        timeout=120,
    )
    summary = json.loads(proc.stdout.decode("utf-8"))
    opt = summary["optimized_build"]
    assert opt["total_saved_bytes"] > 0
    return {"example": "10_asset_pipeline_build", **opt}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    args = parser.parse_args()
    exe = args.executable.resolve()
    with tempfile.TemporaryDirectory(prefix="moonpngshrink-examples-") as temp:
        work = Path(temp)
        fns = [
            example_01_screenshot_recompress,
            example_02_transparent_to_palette,
            example_03_same_rgb_distinct_alpha,
            example_04_metadata_and_fallback,
            example_05_library_and_cli_errors,
            example_06_indexed_reoptimize,
            example_07_grayscale_and_la,
            example_08_budget_presets_compare,
            example_09_batch_and_resume,
            example_10_asset_pipeline_build,
        ]
        results = [fn(exe, work) for fn in fns]
        print(json.dumps({"passed": len(results), "examples": results}, indent=2))


if __name__ == "__main__":
    main()
