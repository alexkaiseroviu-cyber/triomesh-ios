#!/usr/bin/env python3
"""Fail when Swift names a triomesh_engine symbol the C header does not declare."""

import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
header = (root / "engine/include/triomesh/engine.h").read_text()
declared = set(re.findall(r"\b(triomesh_engine_[A-Za-z0-9_]+)\b", header))
missing = []
for path in root.rglob("*.swift"):
    if any(part in {".git", "build"} for part in path.parts):
        continue
    for name in set(re.findall(r"\b(triomesh_engine_[A-Za-z0-9_]+)\b", path.read_text())):
        if name not in declared:
            missing.append(f"{path.relative_to(root)}: {name}")
if missing:
    print("Swift calls an engine symbol the C header does not declare:", file=sys.stderr)
    print("\n".join(missing), file=sys.stderr)
    sys.exit(1)
