#!/usr/bin/env python3
"""Post-process ReXGlue generated C++ for the Driver SF iOS build.

Currently this is intentionally conservative: it verifies that codegen produced
a usable source set, and applies only a harmless no-op marker if needed. Game
specific fixes belong in game_fixes.cpp, and runtime/codegen fixes belong in
runtime-patches/, where they can be reviewed as patches.
"""

import argparse
import sys
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("generated_dir", type=Path)
    args = parser.parse_args()
    generated = args.generated_dir.resolve()

    sources = generated / "sources.cmake"
    pch = generated / "driversf_pch.h"
    init = generated / "driversf_init.cpp"

    missing = [p.name for p in (sources, pch, init) if not p.is_file()]
    if missing:
        parser.exit(1, f"FAIL: generated output is missing: {', '.join(missing)}\n")

    text = sources.read_text(encoding="utf-8", errors="replace")
    if 'set(GENERATED_PREFIX "driversf")' not in text:
        parser.exit(1, "FAIL: generated sources.cmake does not declare prefix 'driversf'\n")

    print(f"Generated Driver SF sources OK: {generated}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
