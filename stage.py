#!/usr/bin/env python3
"""Stage the Driver: San Francisco XEX for ReXGlue code generation.

The build expects a plain XEX. Pass either:
  - a Default.xex file
  - a folder containing Default.xex (including extracted_xiso)
  - a folder containing assets/default.xex

An ISO is not parsed here: extract it first with extract-xiso, then pass the
extracted folder/XEX. This keeps staging deterministic and avoids guessing at
XISO sector layout.
"""

import argparse
import hashlib
import json
import shutil
import tempfile
from pathlib import Path


PROJECT = Path(__file__).resolve().parent


def write_if_changed(path: Path, data: bytes) -> None:
    if path.is_file() and path.read_bytes() == data:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as scratch:
        staged = Path(scratch) / path.name
        staged.write_bytes(data)
        staged.replace(path)


def locate_xex(source: Path) -> Path:
    if source.is_file():
        if source.suffix.lower() != ".xex":
            raise ValueError(f"expected a .xex file, got {source}")
        return source

    if not source.is_dir():
        raise ValueError(f"not a file or directory: {source}")

    for candidate in (
        source / "Default.xex",
        source / "default.xex",
        source / "extracted_xiso" / "Default.xex",
        source / "extracted_xiso" / "default.xex",
        source / "assets" / "default.xex",
    ):
        if candidate.is_file():
            return candidate

    raise ValueError(
        f"no Default.xex found in {source}; extract the XISO first and pass the folder"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Default.xex, a folder, or the assets folder")
    parser.add_argument("--work-dir", type=Path, default=PROJECT / "local")
    args = parser.parse_args()

    try:
        xex = locate_xex(args.source.resolve())
        executable = xex.read_bytes()
        if executable[:4] != b"XEX2":
            raise ValueError(f"{xex} does not start with the XEX2 magic")

        work_dir = args.work_dir.resolve()
        work_dir.mkdir(mode=0o700, parents=True, exist_ok=True)

        write_if_changed(work_dir / "input" / "default.xex", executable)
        for relative in (
            Path("driversf_manifest.toml"),
            Path("templates/codegen/register_cpp.inja"),
            Path("game_fixes.cpp"),
            Path("renderer_options.h"),
        ):
            write_if_changed(work_dir / relative, (PROJECT / relative).read_bytes())

        # A small provenance record for debugging. Never include it in the IPA.
        record = {
            "source": str(xex),
            "size": len(executable),
            "sha256": hashlib.sha256(executable).hexdigest(),
        }
        write_if_changed(
            work_dir / "stage.json",
            (json.dumps(record, indent=2, sort_keys=True) + "\n").encode("utf-8"),
        )
    except (OSError, ValueError) as exc:
        parser.exit(1, f"FAIL Driver SF: {exc}\n")

    print(f"Staged {xex} ({len(executable)} bytes) in {work_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
