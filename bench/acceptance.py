"""Download pinned PNGs, run comparisons, and independently verify RGBA and chunks."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import struct
import tempfile
import time
from urllib.request import urlopen
import zlib

import PIL
from PIL import Image
import psutil

SIGNATURE = b"\x89PNG\r\n\x1a\n"
KNOWN = set(b"IHDR PLTE IDAT IEND tRNS cHRM gAMA iCCP sBIT sRGB cICP mDCV cLLI "
            b"bKGD hIST pHYs sPLT tIME iTXt tEXt zTXt".split())
HERE = Path(__file__).resolve().parent


def sha(data):
    return hashlib.sha256(data).hexdigest()


def chunks(data):
    if not data.startswith(SIGNATURE):
        raise ValueError("signature")
    result = []
    offset = len(SIGNATURE)
    while offset + 12 <= len(data):
        size = struct.unpack_from(">I", data, offset)[0]
        end = offset + size + 12
        tag, payload = data[offset + 4:offset + 8], data[offset + 8:end - 4]
        if end > len(data) or zlib.crc32(tag + payload) != struct.unpack_from(">I", data, end - 4)[0]:
            raise ValueError("bad chunk length or CRC")
        result.append((tag, payload, data[offset:end]))
        offset = end
        if tag == b"IEND" and offset == len(data):
            return result
        if tag == b"IEND":
            break
    raise ValueError("missing IEND or trailing bytes")


def pixels(data):
    with Image.open(io.BytesIO(data)) as image:
        image.verify()
    with Image.open(io.BytesIO(data)) as image:
        return image.size, image.convert("RGBA").tobytes()


def metadata(entries, indexed):
    result = []
    after_data = False
    for tag, payload, _ in entries:
        if tag == b"IDAT":
            after_data = True
        elif tag not in (b"IHDR", b"IEND", b"tRNS") and (tag != b"PLTE" or not indexed):
            result.append((after_data, tag, payload))
    return result


def verify(original, candidate):
    a, b = chunks(original), chunks(candidate)
    if pixels(original) != pixels(candidate):
        raise ValueError("straight RGBA pixels differ")
    if metadata(a, a[0][1][9] == 3) != metadata(b, b[0][1][9] == 3):
        raise ValueError("preserved chunk data or placement differs")
    if original != candidate and any(tag not in KNOWN and not tag[3] & 32 for tag, _, _ in a):
        raise ValueError("contains a chunk marked unsafe to copy")
    # With the source representation intact, tRNS must remain byte-for-byte.
    if a[0][1][8:10] == b[0][1][8:10]:
        if [x[1] for x in a if x[0] == b"tRNS"] != [x[1] for x in b if x[0] == b"tRNS"]:
            raise ValueError("source transparency chunk differs")


def transplant(original, encoded):
    prior, new = chunks(original), chunks(encoded)
    if prior[0][1] != new[0][1]:
        raise ValueError("default encoder changed the header")
    output = [SIGNATURE]
    emitted = False
    for tag, _, raw in prior:
        if tag != b"IDAT":
            output.append(raw)
        elif not emitted:
            output.extend(raw for tag, _, raw in new if tag == b"IDAT")
            emitted = True
    return b"".join(output)


def measure(command):
    start = time.perf_counter()
    peak = 0
    with tempfile.TemporaryFile() as stdout_file, tempfile.TemporaryFile() as stderr_file:
        process = psutil.Popen(command, stdout=stdout_file, stderr=stderr_file)
        while process.poll() is None:
            try:
                memory = process.memory_info()
                peak = max(peak, getattr(memory, "peak_wset", memory.rss))
            except psutil.Error:
                pass
            if time.perf_counter() - start > 300:
                process.kill()
                process.wait()
                raise RuntimeError(f"{command[0]} timed out")
            time.sleep(0.002)
        stdout_file.seek(0)
        stderr_file.seek(0)
        stdout, stderr = stdout_file.read(), stderr_file.read()
    if process.returncode:
        raise RuntimeError(f"{command[0]} exited {process.returncode}: {(stderr or stdout).decode(errors='replace')}")
    return stdout, dict(milliseconds=round(1000 * (time.perf_counter() - start), 2),
                        peak_rss_sampled_bytes=peak or None)


def obtain(sample, path, download):
    if not path.exists() and download:
        with urlopen(sample["url"], timeout=60) as response:
            path.write_bytes(response.read())
    data = path.read_bytes()
    if sha(data) != sample["sha256"]:
        raise ValueError(f"SHA-256 mismatch for {path}")
    if data[24] != 8 or data[25] not in (2, 6) or data[28] != 0:
        raise ValueError(f"out-of-scope sample {path}")
    pixels(data)
    return data


def default_baseline(data, work, baseline):
    raw, encoded = work / "pixels.raw", work / "moonpng.png"
    with Image.open(io.BytesIO(data)) as image:
        width, height = image.size
        channels = 3 if data[25] == 2 else 4
        raw.write_bytes(image.convert("RGB" if channels == 3 else "RGBA").tobytes())
    _, metrics = measure(["node", baseline, raw, encoded, str(width), str(height), str(channels)])
    try:
        candidate = transplant(data, encoded.read_bytes())
        verify(data, candidate)
    except ValueError as error:
        return data, {**metrics, "fallback": str(error)}
    return (candidate, metrics) if len(candidate) < len(data) else (
        data, {**metrics, "fallback": "original no larger", "default_bytes": len(candidate)}
    )


def pillow_baseline(data):
    encoded = io.BytesIO()
    with Image.open(io.BytesIO(data)) as image:
        image.save(encoded, format="PNG")
    try:
        candidate = transplant(data, encoded.getvalue())
        verify(data, candidate)
        return min((data, candidate), key=len)
    except ValueError:
        return data


def run_sample(sample, args, work):
    source = args.work / "corpus" / sample["name"]
    data = obtain(sample, source, args.download)
    baseline, baseline_metrics = default_baseline(data, work, args.baseline)
    pillow = pillow_baseline(data)
    output_dir = args.work / "outputs"
    output_dir.mkdir(exist_ok=True)
    oxi = output_dir / ("oxi-" + sample["name"])
    oxi.unlink(missing_ok=True)
    _, oxi_metrics = measure([args.oxipng, "-q", "-o", "2", "--out", oxi, source])
    oxi_data = oxi.read_bytes() if oxi.exists() else data
    oxi_record = {**oxi_metrics, "bytes": len(oxi_data), "sha256": sha(oxi_data)}
    try:
        verify(data, oxi_data)
        oxi_record["comparable"] = True
    except (ValueError, OSError) as error:
        oxi_record.update(comparable=False, reason=str(error))
    row = {**sample, "input_bytes": len(data), "baseline_bytes": len(baseline),
           "baseline_sha256": sha(baseline), "baseline": baseline_metrics,
           "pillow_default_bytes": len(pillow), "oxipng": oxi_record}
    if args.optimizer:
        output = output_dir / sample["name"]
        output.unlink(missing_ok=True)
        stdout, metrics = measure([args.optimizer, source, output])
        result = output.read_bytes()
        verify(data, result)
        if len(result) > len(data):
            raise ValueError("optimizer grew source")
        row.update(output_bytes=len(result), output_sha256=sha(result),
                   savings_vs_input=len(data) - len(result),
                   savings_vs_baseline=len(baseline) - len(result),
                   indexed=chunks(result)[0][1][9] == 3,
                   optimizer=json.loads(stdout), **metrics)
    return row


def totals(rows):
    fields = ("input_bytes", "baseline_bytes", "pillow_default_bytes", "output_bytes")
    return {field: sum(row[field] for row in rows) for field in fields if rows and field in rows[0]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, default=Path(".acceptance"))
    parser.add_argument("--download", action="store_true")
    parser.add_argument("--baseline", type=Path, required=True, help="compiled MoonPNG JS adapter")
    parser.add_argument("--oxipng", type=Path, required=True)
    parser.add_argument("--optimizer", type=Path)
    args = parser.parse_args()
    samples = json.loads((HERE / "corpus.json").read_text(encoding="utf-8"))
    args.work.mkdir(exist_ok=True)
    (args.work / "corpus").mkdir(exist_ok=True)
    work = args.work / "scratch"
    work.mkdir(exist_ok=True)
    rows = []
    for sample in samples:
        row = run_sample(sample, args, work)
        rows.append(row)
        print(sample["name"], row.get("output_bytes", row["baseline_bytes"]), flush=True)
    flat = totals([row for row in rows if row["group"] == "flat/icon"])
    full = totals(rows)
    report = {"pillow_version": PIL.__version__, "zlib_version": zlib.ZLIB_RUNTIME_VERSION,
              "totals": full, "flat_icon_totals": flat, "files": rows}
    if args.optimizer:
        report["better_than_baseline_count"] = sum(row["savings_vs_baseline"] > 0 for row in rows)
        report["flat_savings_percent"] = 100 * (flat["baseline_bytes"] - flat["output_bytes"]) / flat["baseline_bytes"]
    report_path = args.work / ("effect.json" if args.optimizer else "baseline.json")
    report_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in report.items() if key != "files"}, indent=2))
    if args.optimizer:
        assert len(rows) >= 30
        assert report["better_than_baseline_count"] >= 6
        assert report["flat_savings_percent"] >= 3


if __name__ == "__main__":
    main()
