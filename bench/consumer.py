"""Build a clean external project against the unpacked local module archive."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
from zipfile import ZipFile

# Independently encoded 1x1 RGB PNG with a single opaque pixel.
SOURCE = (
    "89504e470d0a1a0a0000000d4948445200000001000000010802000000907753de"
    "0000000c49444154789c636064620600000e0007d76fe4780000000049454e44ae426082"
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonpngshrink-consumer-") as temp:
        root = Path(temp)
        dependency = root / "vendor"
        with ZipFile(args.archive) as archive:
            names = archive.namelist()
            forbidden = {"goal.md", "AGENTS.md", "copilot-setup-steps.yml"}
            if any(Path(name).name in forbidden for name in names):
                raise ValueError("local planning or AI configuration entered the package")
            archive.extractall(dependency)
        manifests = list(dependency.rglob("moon.mod"))
        if len(manifests) != 1:
            raise ValueError("expected one module in the package archive")
        consumer = root / "consumer"
        consumer.mkdir()
        (root / "moon.work").write_text(
            "members = " + json.dumps(["consumer", manifests[0].parent.relative_to(root).as_posix()]) + "\n",
            encoding="utf-8",
        )
        (consumer / "moon.mod").write_text(
            'name = "local/consumer"\nversion = "0.0.1"\n'
            'import { "howhere7/moonpngshrink@0.1.0" }\n', encoding="utf-8",
        )
        (consumer / "moon.pkg").write_text(
            'import {\n  "howhere7/moonpngshrink" @shrink,\n}\n'
            'pkgtype(kind: "executable")\n', encoding="utf-8",
        )
        literal = "".join(f"\\x{value:02x}" for value in bytes.fromhex(SOURCE))
        (consumer / "main.mbt").write_text(f'''fn main raise {{
  let source = b"{literal}"
  let options = {{ ..@shrink.Options::default(), max_candidates: 0 }}
  let result = @shrink.optimize_png(source, options)
  if result.bytes != source || result.report.reason != BudgetExhausted {{
    fail("unexpected library result")
  }}
  println("clean consumer OK")
}}
''', encoding="utf-8")
        for target in ("native", "js"):
            subprocess.run(["moon", "run", ".", "--target", target], cwd=consumer, check=True)


if __name__ == "__main__":
    main()
