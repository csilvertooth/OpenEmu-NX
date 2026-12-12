#!/bin/bash
# Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$repo/build"
scratch="$(mktemp -d "$repo/build/nx-stun-check.XXXXXX")"
export TMPDIR="$scratch/"
trap 'rm -rf "$scratch"' EXIT
python3 - "$repo" "$scratch" <<'PYCODE'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
src = (root/'OpenEmu/NetworkPlayController.swift').read_text()
# Limit the standalone check to the probe, excluding any following AppKit views.
start = src.index('private final class NXSTUNProbe:')
end = src.index('\n}', start) + 2
(out/'Probe.swift').write_text('import Foundation\nimport Network\n' + src[start:end] + '\n' + (root/'Scripts/check-network-stun.swift').read_text())
PYCODE
swiftc -module-cache-path "$scratch/modules" -parse-as-library "$scratch/Probe.swift" -o "$scratch/check"
"$scratch/check" "$@"
