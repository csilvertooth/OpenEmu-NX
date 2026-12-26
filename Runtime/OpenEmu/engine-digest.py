#!/usr/bin/env python3
# Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
"""Digest an engine's tracked sources so online peers built from them can match.

Usage: engine-digest.py --print <engine>
       engine-digest.py <output header> <engine>
"""
import hashlib
import os
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
ENGINES = {
    "nestopia": ("Nestopia/core",),
    "genesisplus": ("GenesisPlus/genplusgx_source",),
    "mgba": ("mGBA/src", "mGBA/include"),
}


def engine_digest(engine):
    digest = hashlib.sha256(b"NX online contract v1\n")
    names = set()
    for source in ENGINES[engine]:
        result = subprocess.run(["git", "-C", str(ROOT), "ls-files", "-z", "--cached", "--", source],
                                capture_output=True)
        if result.returncode:
            raise SystemExit("Could not list engine sources: " + os.fsdecode(result.stderr).strip())
        listed = set(filter(None, result.stdout.split(b"\0")))
        if not listed:
            raise SystemExit("No tracked engine sources in " + source)
        names |= listed
    for name in sorted(names):
        try:
            content = (ROOT / os.fsdecode(name)).read_bytes()
        except OSError as error:
            raise SystemExit("Missing engine source: %s" % error)
        digest.update(name + b"\0" + hashlib.sha256(content).digest())
    return digest.hexdigest()


def main(arguments):
    if len(arguments) != 2 or arguments[1] not in ENGINES:
        raise SystemExit(__doc__.strip() + "\nEngines: " + ", ".join(ENGINES))
    value = engine_digest(arguments[1])
    if arguments[0] == "--print":
        print(value)
        return
    text = '#pragma once\n#define NX_ENGINE_DIGEST "%s"\n' % value
    output = pathlib.Path(arguments[0])
    output.parent.mkdir(parents=True, exist_ok=True)
    # Keep the timestamp when nothing changed, so the core is not recompiled.
    if not output.exists() or output.read_text() != text:
        output.write_text(text)


if __name__ == "__main__":
    main(sys.argv[1:])
