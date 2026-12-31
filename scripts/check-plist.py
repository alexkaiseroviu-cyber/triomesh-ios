#!/usr/bin/env python3
"""Validate property lists passed on the command line, or every plist in the repo."""

import plistlib
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
paths = [Path(argument) for argument in sys.argv[1:]]
if not paths:
    paths = [path for path in root.rglob("*.plist") if ".git" not in path.parts and "build" not in path.parts]
failed = False
for path in paths:
    try:
        plistlib.loads(path.read_bytes())
    except (OSError, plistlib.InvalidFileException, ValueError) as exc:
        print(f"{path}: {exc}", file=sys.stderr)
        failed = True
if failed:
    sys.exit(1)
