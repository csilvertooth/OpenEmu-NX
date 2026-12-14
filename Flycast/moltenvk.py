# Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
"""Pinned Flycast dependencies. All archives and products stay in the build directory."""
from pathlib import Path
import hashlib
import subprocess


def prepare(out):
    folder = out / "vk"
    folder.mkdir(exist_ok=True)

    def fetch(name, url, digest, marker, *members):
        archive = folder / name
        if not archive.exists():
            tmp = archive.with_suffix(".download")
            subprocess.run(["curl", "-fsSL", "--retry", "3", "-o", tmp, url], check=True)
            tmp.replace(archive)
        with archive.open("rb") as stream:
            sha = hashlib.sha256()
            for chunk in iter(lambda: stream.read(1048576), b""):
                sha.update(chunk)
        if sha.hexdigest() != digest:
            raise ValueError(f"Unexpected checksum for {archive}")
        stamp = folder / digest
        if not stamp.exists() or not (folder / marker).exists():
            subprocess.run(["tar", "xf", archive, *members], cwd=folder, check=True)
            stamp.touch()

    fetch("all.tar", "https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.2/MoltenVK-all.tar",
          "562a15a29bc358446a56a4091c5f7e08f604184187c1d34f712148b61ef17276",
          "MoltenVK/MoltenVK/static/MoltenVK.xcframework/Info.plist", "MoltenVK/MoltenVK/static", "MoltenVK/LICENSE")
    fetch("glsl.tar.gz", "https://codeload.github.com/KhronosGroup/glslang/tar.gz/refs/tags/15.4.0",
          "b16c78e7604b9be9f546ee35ad8b6db6f39bbbbfb19e8d038b6fe2ea5bba4ff4",
          "glslang-15.4.0/CMakeLists.txt")
    (folder / "FlycastDependencies.txt").write_text(
        "MoltenVK 1.4.2\n" + (folder / "MoltenVK/LICENSE").read_text()
        + "\nGLSLang 15.4.0\n" + (folder / "glslang-15.4.0/LICENSE.txt").read_text())


if __name__ == "__main__":
    import sys
    prepare(Path(sys.argv[1]))
