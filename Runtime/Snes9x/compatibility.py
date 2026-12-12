#!/usr/bin/env python3
# Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
import hashlib, pathlib, sys
root = pathlib.Path(__file__).resolve().parents[2]
h = hashlib.sha256(b"NX SNES portable ABI1;32040Hz;Gaussian;RIGHTSHIFT_IS_SAR;no-fast-math;frame-audio-v1\n")
files = [p for folder in (root/"SNES9x/src", root/"Runtime/Snes9x") for p in folder.rglob("*")
         if p.suffix in (".cpp", ".c", ".h", ".hpp") and p.name not in ("compatibility_generated.h", "identity.cpp", "header_check.c")]
for p in sorted(files):
    h.update(str(p.relative_to(root)).encode()+b"\0"+p.read_bytes()+b"\0")
out = pathlib.Path(sys.argv[1]); out.parent.mkdir(parents=True, exist_ok=True)
text = '#pragma once\n#define NX_SNES_COMPATIBILITY_ID "'+h.hexdigest()+'"\n'
if not out.exists() or out.read_text()!=text: out.write_text(text)
