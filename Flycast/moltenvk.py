# Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
"""Pinned Flycast dependencies. All archives and products stay in the build directory.

python3 Flycast/moltenvk.py OUT          fetch, verify and unpack into OUT/vk
python3 Flycast/moltenvk.py --check OUT  report what is ready in OUT/vk; changes nothing
"""
from pathlib import Path
import argparse
import hashlib
import subprocess
import sys

# The only place these pins live. "members" limits what is unpacked; empty means everything.
ARCHIVES = {
    "moltenvk": {
        "title": "MoltenVK 1.4.2",
        "name": "all.tar",
        "url": "https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.2/MoltenVK-all.tar",
        "sha256": "562a15a29bc358446a56a4091c5f7e08f604184187c1d34f712148b61ef17276",
        "marker": "MoltenVK/MoltenVK/static/MoltenVK.xcframework/Info.plist",
        "license": "MoltenVK/LICENSE",
        "members": ["MoltenVK/MoltenVK/static", "MoltenVK/LICENSE"],
    },
    "glslang": {
        "title": "GLSLang 15.4.0",
        "name": "glsl.tar.gz",
        "url": "https://codeload.github.com/KhronosGroup/glslang/tar.gz/refs/tags/15.4.0",
        "sha256": "b16c78e7604b9be9f546ee35ad8b6db6f39bbbbfb19e8d038b6fe2ea5bba4ff4",
        "marker": "glslang-15.4.0/CMakeLists.txt",
        "license": "glslang-15.4.0/LICENSE.txt",
        "members": [],
    },
}


def download(url, path):
    subprocess.run(["curl", "-fsSL", "--retry", "3", "-o", path, url], check=True)


def file_sha256(path):
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1048576), b""):
            sha.update(chunk)
    return sha.hexdigest()


def missing_files(folder, item):
    """The unpacked files, stamp included, that are not there."""
    return [name for name in (item["sha256"], item["marker"], item["license"])
            if not (folder / name).is_file()]


def prepare(out):
    # tar runs inside the folder, so a relative OUT has to become absolute first.
    folder = Path(out).resolve() / "vk"
    folder.mkdir(parents=True, exist_ok=True)
    for item in ARCHIVES.values():
        archive = folder / item["name"]
        if not archive.exists():
            tmp = archive.with_suffix(".download")
            download(item["url"], tmp)
            tmp.replace(archive)
        if file_sha256(archive) != item["sha256"]:
            raise ValueError(f"Unexpected checksum for {archive}. Delete that file and run this again.")
        if missing_files(folder, item):
            subprocess.run(["tar", "xf", archive, *item["members"]], cwd=folder, check=True)
            (folder / item["sha256"]).touch()
    (folder / "FlycastDependencies.txt").write_text("\n".join(
        f"{item['title']}\n" + (folder / item["license"]).read_text() for item in ARCHIVES.values()))


def problem(folder, item):
    """What is wrong with one dependency, or None. Reads only."""
    archive = folder / item["name"]
    try:
        if not archive.is_file():
            return f"{archive} is missing"
        if file_sha256(archive) != item["sha256"]:
            return f"{archive} has the wrong checksum; delete that file first"
        missing = missing_files(folder, item)
    except OSError as error:
        return f"{archive} cannot be checked: {error.strerror}"
    return f"not fully unpacked in {folder}, missing {', '.join(missing)}" if missing else None


def check(out):
    """Print one line per dependency; True when both are ready. Writes nothing."""
    folder = Path(out).resolve() / "vk"
    setup = "Tools/OpenEmuSetup/setup.sh"
    has_setup = (Path(__file__).resolve().parent.parent / setup).is_file()
    fix = f"bash {setup}" if has_setup else "python3 Flycast/moltenvk.py build/flycast"
    ready = True
    for name, item in ARCHIVES.items():
        seen = problem(folder, item)
        if seen:
            ready = False
            print(f"FAIL  {name} {seen}   (fix: {fix})")
        else:
            print(f"ok    {name} {item['title']} verified and unpacked")
    return ready


def main():
    parser = argparse.ArgumentParser(description="Prepare or check the pinned Flycast dependencies.")
    parser.add_argument("--check", action="store_true", help="only report what is ready; change nothing")
    parser.add_argument("out", type=Path, metavar="OUT", help="the folder that holds vk, normally build/flycast")
    args = parser.parse_args()
    if args.check:
        return 0 if check(args.out) else 1
    try:
        prepare(args.out)
    except ValueError as error:
        return str(error)
    return 0


if __name__ == "__main__":
    sys.exit(main())
