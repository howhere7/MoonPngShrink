"""Build a clean external project against the unpacked local module archive across native, js, and wasm-gc."""
import argparse
import io
import json
from pathlib import Path
import re
import subprocess
import tempfile
from zipfile import ZipFile

from PIL import Image

# Independently encoded 1x1 RGB PNG with a single opaque pixel.
SOURCE = (
    "89504e470d0a1a0a0000000d4948445200000001000000010802000000907753de"
    "0000000c49444154789c636064620600000e0007d76fe4780000000049454e44ae426082"
)


def module_version(manifest):
    match = re.search(r'^version\s*=\s*"([^"]+)"', manifest.read_text(encoding="utf-8"), re.MULTILINE)
    if not match:
        raise ValueError(f"missing version in {manifest}")
    return match.group(1)


def main():
    project = Path(__file__).resolve().parents[1]
    version = module_version(project / "moon.mod")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", nargs="?", type=Path,
                        default=project / "_build" / "publish" / f"howhere7-moonpngshrink-{version}.zip")
    args = parser.parse_args()
    print(f"Checking {args.archive.name} against howhere7/moonpngshrink@{version}", flush=True)
    with tempfile.TemporaryDirectory(prefix="moonpngshrink-consumer-") as temp:
        root = Path(temp)
        dependency = root / "vendor"
        with ZipFile(args.archive) as archive:
            names = archive.namelist()
            forbidden = {"goal.md", "AGENTS.md", "copilot-setup-steps.yml", "项目申报书.md"}
            if any(Path(name).name in forbidden for name in names):
                raise ValueError("local planning or AI configuration entered the package")
            if not any(Path(name).name == "README.mbt.md" for name in names):
                raise ValueError("Mooncakes README is missing")
            if any(set(Path(name).parts) & {".acceptance", ".githooks", "bench", "examples"} for name in names):
                raise ValueError("non-package files entered the archive")
            archive.extractall(dependency)
        manifests = list(dependency.rglob("moon.mod"))
        if len(manifests) != 1:
            raise ValueError("expected one module in the package archive")
        if module_version(manifests[0]) != version:
            raise ValueError(f"wrong package version, expected {version}")
        readme = (manifests[0].parent / "README.mbt.md").read_text(encoding="utf-8")
        if f"moon add howhere7/moonpngshrink@{version}" not in readme:
            raise ValueError("Mooncakes install example does not match the package version")
        consumer = root / "consumer"
        consumer.mkdir()
        (root / "moon.work").write_text(
            "members = " + json.dumps(["consumer", manifests[0].parent.relative_to(root).as_posix()]) + "\n",
            encoding="utf-8",
        )
        (consumer / "moon.mod").write_text(
            'name = "local/consumer"\nversion = "0.0.1"\n'
            f'import {{ "howhere7/moonpngshrink@{version}" }}\n', encoding="utf-8",
        )
        (consumer / "moon.pkg").write_text(
            'import {\n  "howhere7/moonpngshrink" @shrink,\n}\n'
            'pkgtype(kind: "executable")\n', encoding="utf-8",
        )
        literal = "".join(f"\\x{value:02x}" for value in bytes.fromhex(SOURCE))
        # Exercise actual compression as well as budget fallback in the clean consumer.
        png = io.BytesIO()
        Image.new("LA", (32, 8), (124, 51)).save(png, format="PNG", compress_level=0)
        gray = "".join(f"\\x{value:02x}" for value in png.getvalue())
        (consumer / "main.mbt").write_text(f'''fn main raise {{
  let source = b"{literal}"
  let options = {{ ..@shrink.Options::fast(), max_candidates: 0 }}
  let result = @shrink.optimize_png(source, options)
  if result.bytes != source || result.report.reason != BudgetExhausted || result.report.schema_version != 2 {{
    fail("unexpected library result")
  }}
  let gray = b"{gray}"
  let optimized = @shrink.optimize_png(gray, @shrink.Options::default())
  if optimized.report.status != Optimized || optimized.bytes.length() >= gray.length() ||
    !(optimized.report.chosen is Some({{ verified: true, .. }})) {{
    fail("consumer did not get a verified, smaller PNG")
  }}
  println("clean consumer OK")
}}
''', encoding="utf-8")
        for target in ("native", "js", "wasm-gc"):
            subprocess.run(["moon", "run", ".", "--target", target], cwd=consumer, check=True)


if __name__ == "__main__":
    main()
