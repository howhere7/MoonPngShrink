"""Cross-check the three build manifests against the single-file benchmark."""
import argparse
import hashlib
import json
from pathlib import Path


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def check(work):
    report = read(work / "effect.json")
    files = report["files"]
    # Portable digest covering input/output associations, independent of paths and timing.
    hashes = sorted((r["sha256"], r["output_sha256"]) for r in files)
    digest = hashlib.sha256("".join(f"{a} {b}\n" for a, b in hashes).encode()).hexdigest()
    print(f"Verified {len(files)} pairs, SHA-256 {digest}")
    expected = {r["path"]: r for r in files if r["repo"] == "SuperTux/supertux"}
    if len(expected) != 24:
        raise ValueError("incomplete SuperTux project")
    for preset in ("fast", "default", "deep"):
        dist = work / f"build-{preset}" / "dist_optimized"
        manifest = read(dist / "manifest.json")
        batch = read(dist / "shrink-report.json")
        if (manifest["preset"] != preset or batch["preset"] != preset
                or batch["skipped_count"] or batch["error_count"]):
            raise ValueError(f"incomplete build for {preset}")
        if [f["path"] for f in manifest["files"]] != sorted(expected):
            raise ValueError(f"unexpected or missing paths for {preset}")
        for entry, item in zip(manifest["files"], batch["files"], strict=True):
            rel = entry["path"]
            ref = expected[rel]
            if (entry["input_sha256"] != ref["sha256"] or item["path"] != rel
                    or int(item["work_used"]) > int(batch["budget"]["max_work"])):
                raise ValueError(f"input or work budget mismatch for {preset}/{rel}")
            if preset == "default" and entry["output_sha256"] != ref["output_sha256"]:
                raise ValueError(f"single and batch output differ at {rel}")
        print(preset, "bytes", batch["total_output_bytes"], "work",
              sum(int(f["work_used"]) for f in batch["files"]), "ms", batch["elapsed_ms"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("work", type=Path)
    check(parser.parse_args().work)
