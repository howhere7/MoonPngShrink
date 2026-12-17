#!/usr/bin/env bash
set -euo pipefail

workspace="$(cd "$(dirname "$0")/.." && pwd)"
cd "$workspace"
mkdir -p .acceptance/tools
baseline_revision=d2c09c7a088eff6a4e26bd02dc35774d8466e374
previous_revision=1dd74fb4b54aea75aaa44d4dd8acbbd9df0248ee
previous=".acceptance/tools/MoonPngShrink-$previous_revision"
oxipng_version=10.2.1
baseline=".acceptance/tools/moonpng-$baseline_revision"
oxipng=".acceptance/tools/oxipng-$oxipng_version-x86_64-unknown-linux-musl"
if [ ! -d "$previous" ]; then
  if git cat-file -e "$previous_revision^{commit}" 2>/dev/null; then
    git archive --prefix="MoonPngShrink-$previous_revision/" "$previous_revision" | tar -x -C .acceptance/tools
  else
    curl -fsSL --retry 3 "https://codeload.github.com/howhere7/MoonPngShrink/tar.gz/$previous_revision" |
      tar -xz -C .acceptance/tools
  fi
fi
(cd "$previous" && moon build --target native --release cmd/main)
if [ ! -d "$baseline" ]; then
  curl -fsSL --retry 3 "https://codeload.github.com/cn-cheems/moonpng/tar.gz/$baseline_revision" |
    tar -xz -C .acceptance/tools
fi
if [ ! -x "$oxipng/oxipng" ]; then
  curl -fsSL --retry 3 "https://github.com/oxipng/oxipng/releases/download/v$oxipng_version/$(basename "$oxipng").tar.gz" |
    tar -xz -C .acceptance/tools
fi
mkdir -p "$baseline/cmd/shrink_baseline"
cp bench/moonpng.main.mbt.txt "$baseline/cmd/shrink_baseline/main.mbt"
cp bench/moonpng.moon.pkg.txt "$baseline/cmd/shrink_baseline/moon.pkg"
(cd "$baseline" && moon build --target js --release cmd/shrink_baseline)
moon build --target native --release cmd/main
python bench/acceptance.py --download \
  --baseline "$baseline/_build/js/release/build/cmd/shrink_baseline/shrink_baseline.js" \
  --oxipng "$oxipng/oxipng" \
  --previous "$previous/_build/native/release/build/cmd/main/main.exe" \
  --optimizer "_build/native/release/build/cmd/main/main.exe"
