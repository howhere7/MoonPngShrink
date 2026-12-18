"""Exercise native CLI publication, progress reasons and independent pixels."""
import argparse
import io
import json
import os
from pathlib import Path
import random
import subprocess
import tempfile
import unittest

from PIL import Image, PngImagePlugin

from acceptance import chunks, verify


class Smoke(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory(prefix="moonpngshrink-")
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)
        self.source = self.root / "源 image.png"
        self.output = self.root / "目标 image.png"

    def invoke(self, *extra, code=0, output=None):
        command = [EXE, *extra, self.source, output or self.output]
        result = subprocess.run(command, capture_output=True, check=False, timeout=30)
        self.assertEqual(result.returncode, code, result.stderr.decode(errors="replace"))
        return json.loads(result.stdout)

    def frame(self, *, metadata=None):
        width, height = 153, 89
        randomizer = random.Random(8872)
        values = [(61, 29, 13, 0), (61, 29, 13, 123), (61, 29, 13, 255), (99, 88, 77, 0)]
        image = Image.new("RGBA", (width, height))
        image.putdata(randomizer.choices(values, k=width * height))
        image.save(self.source, compress_level=0, pnginfo=metadata)

    def test_palette_preserves_rgba(self):
        self.frame()
        result = self.invoke()
        self.assertEqual(result["status"], "optimized")
        self.assertEqual(chunks(self.output.read_bytes())[0][1][9], 3)
        verify(self.source.read_bytes(), self.output.read_bytes())

    def test_rgb_transparency_key_survives_exact_conversion(self):
        randomizer = random.Random(9040)
        colors = [(19, 81, 2), (6, 78, 11), (44, 152, 7)]
        image = Image.new("RGB", (157, 79))
        image.putdata(randomizer.choices(colors, k=157 * 79))
        image.save(self.source, transparency=colors[0], compress_level=0)
        report = self.invoke()
        self.assertEqual(report["status"], "optimized")
        verify(self.source.read_bytes(), self.output.read_bytes())

    def test_same_rgb_retains_separate_alpha_entries(self):
        self.frame()
        self.invoke()
        with Image.open(self.output) as output:
            samples = output.convert("RGBA").getcolors(4)
            distinct_alpha = {pixel[3] for _, pixel in samples if pixel[:3] == (61, 29, 13)}
        self.assertEqual(distinct_alpha, {0, 123, 255})

    def test_preserves_color_and_dimensions_metadata(self):
        info = PngImagePlugin.PngInfo()
        info.add(b"gAMA", (45455).to_bytes(4, "big"))
        info.add(b"pHYs", (1000).to_bytes(4, "big") * 2 + b"\x01")
        info.add_text("Description", "Preserve this text")
        self.frame(metadata=info)
        result = self.invoke()
        self.assertEqual(result["status"], "optimized")
        verify(self.source.read_bytes(), self.output.read_bytes())

    def test_budget_exhaustion_is_success_with_identical_output(self):
        self.frame()
        result = self.invoke("--max-candidates", "0")
        self.assertEqual(result["status"], "unchanged")
        self.assertEqual(result["reason"], "budget_exhausted")
        self.assertTrue(result["search_incomplete"])
        self.assertEqual(self.output.read_bytes(), self.source.read_bytes())

    def test_invalid_input_leaves_no_output(self):
        self.source.write_bytes(b"\x89PNG\r\n\x1a\n")
        self.assertEqual(self.invoke(code=3)["reason"], "invalid_png")
        self.assertFalse(self.output.exists())

    def test_unsafe_chunk_returns_original(self):
        info = PngImagePlugin.PngInfo()
        info.add(b"vpAG", b"keep private chunk")
        self.frame(metadata=info)
        self.assertEqual(self.invoke()["reason"], "metadata_policy")
        self.assertEqual(self.output.read_bytes(), self.source.read_bytes())

    def test_missing_directory_does_not_publish(self):
        self.frame()
        self.assertEqual(self.invoke(code=5, output=self.root / "absent" / "image.png")["reason"], "write_error")
        self.assertEqual(list(self.root.glob(".moonpngshrink-*")), [])

    def test_existing_file_and_input_are_never_replaced(self):
        self.frame()
        original = self.source.read_bytes()
        self.output.write_bytes(b"keep me")
        self.assertEqual(self.invoke(code=5)["reason"], "output_exists")
        self.assertEqual(self.invoke(code=5, output=self.source)["reason"], "output_exists")
        self.assertEqual(self.output.read_bytes(), b"keep me")
        self.assertEqual(self.source.read_bytes(), original)
        self.assertEqual(list(self.root.glob(".moonpngshrink-*")), [])

    def test_competing_writers_publish_once(self):
        self.frame()
        command = [EXE, self.source, self.output]
        first = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        second = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        first_stdout, _ = first.communicate(timeout=30)
        second_stdout, _ = second.communicate(timeout=30)
        self.assertEqual(sorted([first.returncode, second.returncode]), [0, 5])
        rejected = first_stdout if first.returncode else second_stdout
        self.assertEqual(json.loads(rejected)["reason"], "output_exists")
        verify(self.source.read_bytes(), self.output.read_bytes())
        self.assertEqual(list(self.root.glob(".moonpngshrink-*")), [])

    def test_png_beyond_supported_scope_is_reported(self):
        # 16-bit grayscale is outside 1.0.0 scope (only 8-bit grayscale/LA/RGB/RGBA and 1/2/4/8-bit indexed).
        Image.new("I;16", (2, 2)).save(self.source)
        self.assertEqual(self.invoke(code=4)["reason"], "unsupported_png")
        self.assertFalse(self.output.exists())

    def test_grayscale_and_gray_alpha_and_indexed_cli(self):
        # 8-bit grayscale with tRNS
        gray = Image.new("L", (64, 16))
        gray.putdata([40 if i % 2 == 0 else 200 for i in range(64 * 16)])
        gray.save(self.source, transparency=40, compress_level=0)
        res = self.invoke()
        self.assertEqual(res["status"], "optimized")
        verify(self.source.read_bytes(), self.output.read_bytes())

        # 8-bit grayscale-alpha
        out_la = self.root / "la.png"
        la = Image.new("LA", (64, 16))
        la.putdata([(80, (i % 4) * 85) for i in range(64 * 16)])
        la.save(self.source, compress_level=0)
        res_la = self.invoke(output=out_la)
        self.assertEqual(res_la["status"], "optimized")
        verify(self.source.read_bytes(), out_la.read_bytes())

        # 8-bit indexed with unused entries -> shrinks to 1-bit
        out_idx = self.root / "indexed.png"
        pal_img = Image.new("P", (64, 16))
        palette = [i % 256 for i in range(768)]
        pal_img.putpalette(palette)
        pal_img.putdata([5 if i % 2 == 0 else 20 for i in range(64 * 16)])
        pal_img.save(self.source, compress_level=0)
        res_idx = self.invoke("--preset", "deep", output=out_idx)
        self.assertEqual(res_idx["status"], "optimized")
        self.assertEqual(res_idx["preset"], "deep")
        self.assertEqual(chunks(out_idx.read_bytes())[0][1][8], 1)
        verify(self.source.read_bytes(), out_idx.read_bytes())

    def test_indexed_mask_with_reordered_alpha_only(self):
        def mask(indices, alpha):
            image = Image.new("P", (4, 1))
            image.putpalette([21, 43, 65] * 2)
            image.putdata(indices)
            out = io.BytesIO()
            image.save(out, format="PNG", bits=1, transparency=alpha)
            return out.getvalue()

        src = mask([0, 0, 1, 1], b"\x00\x80")
        verify(src, mask([1, 1, 0, 0], b"\x80\x00"))
        with self.assertRaisesRegex(ValueError, "straight RGBA"):
            verify(src, mask([0, 0, 1, 1], b"\x80\x00"))

    def test_truecolor_background_survives_palette_conversion(self):
        # Pillow does not emit bKGD from PngInfo, so insert the chunk directly.
        import struct
        import zlib
        self.frame()
        data = self.source.read_bytes()
        body = b"bKGD" + struct.pack(">HHH", 7, 42, 99)
        raw = struct.pack(">I", 6) + body + struct.pack(">I", zlib.crc32(body))
        self.source.write_bytes(data[:33] + raw + data[33:])
        self.invoke()
        result = self.output.read_bytes()
        self.assertEqual(result[25], 3)
        parts = {tag: payload for tag, payload, _ in chunks(result)}
        i = parts[b"bKGD"][0]
        self.assertEqual(parts[b"PLTE"][3*i:3*i+3], bytes([7, 42, 99]))
        verify(self.source.read_bytes(), result)

    def test_presets_fast_and_deep(self):
        self.frame()
        out_fast = self.root / "fast.png"
        out_deep = self.root / "deep.png"
        r_fast = self.invoke("--preset", "fast", output=out_fast)
        r_deep = self.invoke("--preset", "deep", output=out_deep)
        self.assertEqual(r_fast["preset"], "fast")
        self.assertEqual(r_deep["preset"], "deep")
        self.assertLessEqual(r_deep["output_bytes"], r_fast["output_bytes"])
        verify(self.source.read_bytes(), out_fast.read_bytes())
        verify(self.source.read_bytes(), out_deep.read_bytes())

    def batch(self, *flags, code=0):
        result = subprocess.run([EXE, "--batch", *flags, self.root / "assets", self.root / "dist"],
                                capture_output=True, timeout=30)
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        return json.loads(result.stdout)

    def test_batch_invalid_budget_precedes_all_io(self):
        (self.root / "assets").mkdir()
        for flag, value in [("--max-work", "-1"), ("--max-candidates", "257"),
                            ("--max-candidates", "-1")]:
            self.assertEqual(self.batch(flag, value, code=2)["reason"], "invalid_options")
        self.assertFalse((self.root / "dist").exists())

    def test_report_reflects_overrides_even_before_preset(self):
        self.frame()
        (self.root / "assets").mkdir()
        args = ("--no-palette", "--max-candidates", "2", "--max-work", "9007199254740993", "--preset", "deep")
        budget = {"max_candidates": 2, "max_work": "9007199254740993", "allow_palette": False}
        self.assertEqual(self.invoke(*args)["budget"], budget)
        self.assertEqual(self.batch(*args)["budget"], budget)

    def test_batch_sorts_paths_lexically_across_lengths(self):
        src = self.root / "assets"
        src.mkdir()
        for name in ("z.png", "alpha.png", "abc.png"):
            Image.new("L", (2, 2)).save(src / name)
        self.assertEqual([f["path"] for f in self.batch()["files"]], ["abc.png", "alpha.png", "z.png"])

    def test_batch_paths_roundtrip_without_splitting_or_truncation(self):
        nested = self.root / "assets" / "images-🎨"
        nested.mkdir(parents=True)
        name = "深色.PNG" if os.name == "nt" else "深色\nasset.PNG"
        self.frame()
        (nested / name).write_bytes(self.source.read_bytes())
        report = self.batch()
        self.assertEqual([r["path"] for r in report["files"]], [f"{nested.name}/{name}"])
        verify(self.source.read_bytes(), (self.root / "dist" / nested.name / name).read_bytes())

    def test_report_conflict_fails_before_creating_outputs(self):
        src = self.root / "assets"
        src.mkdir()
        Image.new("RGBA", (4, 4)).save(src / "icon.png")
        old = self.root / "report.json"
        old.write_bytes(b"previous report")
        for path, reason in [(old, "output_exists"), (src / "report.json", "invalid_report_path"),
                             (self.root / "dist" / "icon.png", "invalid_report_path")]:
            self.assertEqual(self.batch("--report", path, code=5)["reason"], reason)
            self.assertFalse((self.root / "dist" / "icon.png").exists())
        self.assertEqual(old.read_bytes(), b"previous report")
        self.assertFalse((src / "report.json").exists())

    @unittest.skipIf(os.name == "nt", "POSIX directory links")
    def test_batch_rejects_aliased_output_subdirectories(self):
        src = self.root / "assets"
        (src / "ui").mkdir(parents=True)
        Image.new("RGBA", (4, 4)).save(src / "ui" / "icon.png")
        dist = self.root / "dist"
        dist.mkdir()
        (dist / "ui").symlink_to(src, target_is_directory=True)
        self.assertEqual(self.batch(code=1)["files"][0]["reason"], "write_error")
        self.assertFalse((src / "icon.png").exists())
        proc = subprocess.run([EXE, "--batch", src, self.root / "absent/../assets/new"],
                              capture_output=True, timeout=30)
        self.assertEqual(proc.returncode, 5)
        self.assertFalse((src / "new").exists())

    def test_batch_write_failure_then_retry(self):
        assets = self.root / "assets"
        dist = self.root / "dist"
        (assets / "ui").mkdir(parents=True)
        dist.mkdir()
        self.frame()
        for rel in ("first.png", "ui/badge.png"):
            (assets / rel).write_bytes(self.source.read_bytes())
        obstruction = dist / "ui"
        obstruction.write_bytes(b"existing resource")
        first = self.batch(code=1)
        self.assertEqual([r["reason"] for r in first["files"]], ["smaller", "write_error"])
        self.assertEqual(obstruction.read_bytes(), b"existing resource")
        kept = (dist / "first.png").read_bytes()
        obstruction.unlink()
        second = self.batch(code=1)
        self.assertEqual([r["reason"] for r in second["files"]], ["output_exists", "smaller"])
        self.assertEqual((dist / "first.png").read_bytes(), kept)
        verify(self.source.read_bytes(), (dist / "ui/badge.png").read_bytes())

    def test_batch_directory_and_resume_after_partial_failure(self):
        in_dir = self.root / "assets"
        out_dir = self.root / "dist"
        report_file = self.root / "batch-report.json"
        (in_dir / "icons").mkdir(parents=True)
        (in_dir / "ui").mkdir(parents=True)

        # Valid RGBA, valid grayscale, corrupted PNG, unsupported 16-bit PNG
        self.frame()
        (in_dir / "icons" / "badge.png").write_bytes(self.source.read_bytes())
        gray = Image.new("L", (48, 12))
        gray.putdata([i % 256 for i in range(48 * 12)])
        gray.save(in_dir / "ui" / "shade.png", compress_level=0)
        (in_dir / "ui" / "broken.png").write_bytes(b"\x89PNG\r\n\x1a\nbad")
        Image.new("I;16", (4, 4)).save(in_dir / "ui" / "hdr16.png")

        # Overlapping input/output directory must be rejected
        overlap = subprocess.run(
            [EXE, "--batch", in_dir, in_dir / "sub"],
            capture_output=True, check=False, timeout=30,
        )
        self.assertEqual(overlap.returncode, 5)
        self.assertEqual(json.loads(overlap.stdout)["reason"], "invalid_output_dir")

        # First batch run: 2 succeed, 2 errors -> exit code 1, report written
        proc1 = subprocess.run(
            [EXE, "--batch", "--preset", "fast", "--report", report_file, in_dir, out_dir],
            capture_output=True, check=False, timeout=30,
        )
        self.assertEqual(proc1.returncode, 1)
        rep1 = json.loads(proc1.stdout)
        self.assertEqual(rep1["mode"], "batch")
        self.assertEqual(rep1["total_files"], 4)
        self.assertEqual(rep1["optimized_count"], 2)
        self.assertEqual(rep1["error_count"], 2)
        self.assertEqual(rep1["skipped_count"], 0)
        self.assertTrue(report_file.exists())
        self.assertEqual(json.loads(report_file.read_text(encoding="utf-8")), rep1)
        verify((in_dir / "icons" / "badge.png").read_bytes(), (out_dir / "icons" / "badge.png").read_bytes())
        verify((in_dir / "ui" / "shade.png").read_bytes(), (out_dir / "ui" / "shade.png").read_bytes())

        # Simulate partial failure rerun: remove one output and fix the two bad inputs
        first_badge_bytes = (out_dir / "icons" / "badge.png").read_bytes()
        (out_dir / "ui" / "shade.png").unlink()
        (in_dir / "ui" / "broken.png").unlink()
        (in_dir / "ui" / "hdr16.png").unlink()

        proc2 = subprocess.run(
            [EXE, "--batch", in_dir, out_dir],
            capture_output=True, check=False, timeout=30,
        )
        self.assertEqual(proc2.returncode, 1)
        rep2 = json.loads(proc2.stdout)
        self.assertEqual(rep2["total_files"], 2)
        self.assertEqual(rep2["skipped_count"], 1)
        self.assertEqual(rep2["optimized_count"], 1)
        self.assertEqual(rep2["error_count"], 0)
        # Existing file must never be overwritten!
        self.assertEqual((out_dir / "icons" / "badge.png").read_bytes(), first_badge_bytes)
        verify((in_dir / "ui" / "shade.png").read_bytes(), (out_dir / "ui" / "shade.png").read_bytes())

    def test_tiny_reference_png_can_be_copied(self):
        png = io.BytesIO()
        Image.new("RGB", (1, 1), (1, 2, 3)).save(png, format="PNG")
        self.source.write_bytes(png.getvalue())
        self.assertEqual(self.invoke()["status"], "unchanged")
        self.assertEqual(self.output.read_bytes(), png.getvalue())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    args = parser.parse_args()
    EXE = args.executable.resolve()
    unittest.main(argv=[__file__], verbosity=2)
