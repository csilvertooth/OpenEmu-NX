#!/usr/bin/env python3
# Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
import hashlib
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parents[2]
h = hashlib.sha256(
    b"NX SNES portable ABI1;32040Hz;Gaussian;RIGHTSHIFT_IS_SAR;no-fast-math;frame-audio-v1\n"
)
files = [
    p
    for folder in (root / "SNES9x/src", root / "Runtime/Snes9x")
    for p in folder.rglob("*")
    if p.suffix in (".cpp", ".c", ".h", ".hpp")
    and p.name not in ("compatibility_generated.h", "identity.cpp", "header_check.c")
]
for p in sorted(files):
    h.update(str(p.relative_to(root)).encode() + b"\0" + p.read_bytes() + b"\0")
# Only this startup/teardown revision shares the Mac 0.9.2 netplay identity.
digest = h.hexdigest()
if digest == "f7954618e43c33820a9cd5cc3cbc2d7ead4068ad5772ff616f5093eb6fea4485":
    digest = "9907776264c83cfb730c075432081554a1fc3afc32aad43f6628bc25456377d7"

out = pathlib.Path(sys.argv[1])
out.parent.mkdir(parents=True, exist_ok=True)
text = '#pragma once\n#define NX_SNES_COMPATIBILITY_ID "' + digest + '"\n'
if not out.exists() or out.read_text() != text:
    out.write_text(text)
