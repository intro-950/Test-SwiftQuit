import argparse
import base64
import hashlib
import lzma
from pathlib import Path
import plistlib
import os
import stat
import subprocess
import tempfile
import textwrap
import zipfile


HERE = Path(__file__).parent
INPUTS = HERE / "inputs"
REPO = HERE.parents[1]
DEFAULT_OUTPUT = REPO / "dist" / "SwiftQuit-Patch-v3.zip"
APP_NAME = "Swift Quit.app"
HELPER = "Contents/Library/LoginItems/LaunchAtLoginHelper.app"
SOURCE = "Swift Quit/SwiftQuit.swift"
INFO = "Contents/Info.plist"
ICON = "Contents/Resources/Assets.car"
APP_BINARY = "Contents/MacOS/Swift Quit"
COMMIT = "6fb5ba0f7e514ff6335aed3cce839eb365289d34"
BASE_COMMIT = "e79862878defee63c77012b45f1af74cdb02bf72"


def sha(data):
    return hashlib.sha256(data).hexdigest()


def file_data(root):
    paths = {}
    files = {}
    for path in sorted(root.rglob("*")):
        name = path.relative_to(root).as_posix()
        if path.is_symlink():
            raise ValueError(f"Unexpected symlink {path}")
        if path.is_dir():
            paths[name] = "directory"
        else:
            assert path.is_file(), path
            data = path.read_bytes()
            files[name] = data
            paths[name] = sha(data)
    return paths, files


def delta(old, new):
    # Index fixed blocks from the original, then scan the new file byte-by-byte
    # until a reusable block starts. Extend each hit through the equal bytes.
    size = 48
    offsets = {}
    for index in range(0, len(old) - size + 1, size):
        offsets.setdefault(old[index:index + size], index)
    result = []
    pos = 0
    literal_start = 0
    while pos <= len(new) - size:
        offset = offsets.get(new[pos:pos + size])
        if offset is None:
            pos += 1
            continue
        if pos > literal_start:
            result.append(new[literal_start:pos])
        length = size
        while (pos + length + size <= len(new)
               and offset + length + size <= len(old)
               and new[pos + length:pos + length + size] == old[offset + length:offset + length + size]):
            length += size
        result.append([offset, length])
        pos += length
        literal_start = pos
    if literal_start < len(new):
        result.append(new[literal_start:])
    return result


def unpack_app(name, destination):
    subprocess.run(["/usr/bin/ditto", "-x", "-k", INPUTS / name, destination], check=True)
    return destination / APP_NAME


def sign_test_app(app):
    for target in (app / HELPER, app):
        subprocess.run(
            ["/usr/bin/codesign", "--force", "--sign", "-",
             "--preserve-metadata=entitlements,flags", target],
            check=True,
        )
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)


def make_payload(original, tested):
    old_state, old_data = file_data(original)
    new_state, new_data = file_data(tested)
    assert {p for p, state in old_state.items() if state == "directory"} == {
        p for p, state in new_state.items() if state == "directory"
    }
    marker = b"SQ3: event-driven closing enabled"
    assert marker in new_data[APP_BINARY] and marker not in old_data[APP_BINARY]
    assert old_data[ICON] != new_data[ICON]

    changes = {}
    for path in sorted(old_data.keys() | new_data.keys()):
        old = old_data.get(path, b"")
        if path not in new_data:
            changes[path] = False
            continue
        new = new_data[path]
        if path in old_data and old == new:
            continue
        blocks = delta(old, new)
        assert b"".join(
            block if isinstance(block, bytes) else old[block[0]:block[0] + block[1]]
            for block in blocks
        ) == new
        changes[path] = {
            "Blocks": blocks,
            "SHA256": sha(new),
            "Mode": stat.S_IMODE((tested / path).stat().st_mode),
        }
    assert {INFO, APP_BINARY, ICON} <= changes.keys()

    def line_ranges(path):
        diff = subprocess.check_output(
            ["git", "-C", REPO, "diff", "--unified=0", BASE_COMMIT, COMMIT, "--", path],
            text=True,
        )
        ranges = [line.split(" @@", 1)[0].removeprefix("@@ ") for line in diff.splitlines()
                  if line.startswith("@@ ")]
        assert ranges, path
        return ranges

    window_source = "Swift Quit/LastWindowPolicy.swift"
    payload = {
        "Files": changes,
        "SourceChanges": {
            "Base": BASE_COMMIT,
            "Path": SOURCE,
            "LineRanges": line_ranges(SOURCE),
            "LastWindowPolicy": {"Path": window_source, "LineRanges": line_ranges(window_source)},
            "MenuIconSource": "Swift Quit/Assets.xcassets/MenuIcon.imageset",
            "MenuIconCommit": "50ccf25",
        },
    }
    packed = base64.b85encode(
        lzma.compress(plistlib.dumps(payload, fmt=plistlib.FMT_BINARY))
    ).decode()
    return old_state, packed


def write_archive(output, old_state, packed):
    constant = f"\n\nCOMMIT = {COMMIT!r}\nBASE = {old_state!r}\n"
    body = (HERE / "runtime.py").read_text() + constant
    wrapper = (HERE / "wrapper.sh").read_text()
    commands = {"Инсталлятор.command": "install", "Деинсталлятор.command": "uninstall"}
    with tempfile.TemporaryDirectory(prefix=".swiftquit-output-", dir=output.parent) as directory:
        pending = Path(directory) / output.name
        with zipfile.ZipFile(pending, "w", zipfile.ZIP_DEFLATED) as archive:
            for name, operation in commands.items():
                text = wrapper + f"\nexec /usr/bin/python3 - {operation} \"$target\" <<'SWIFTQUIT_PYTHON'\n" + body
                if operation == "install":
                    lines = "\n".join(textwrap.wrap(packed, 110, break_on_hyphens=False))
                    text += '\nsys.exit(cli("""\n' + lines + '\n"""))\n'
                else:
                    text += "\nsys.exit(cli())\n"
                entry = zipfile.ZipInfo(name)
                entry.create_system = 3
                entry.external_attr = (stat.S_IFREG | 0o755) << 16
                archive.writestr(entry, text + "SWIFTQUIT_PYTHON\n", zipfile.ZIP_DEFLATED)
            archive.write(HERE / "Readme.txt", "Readme.txt")
        with zipfile.ZipFile(pending) as archive:
            if archive.testzip() is not None:
                raise ValueError("The generated patch ZIP did not pass its integrity check.")
        # Publish only after the replacement ZIP passes verification.
        pending.chmod(0o644)
        os.replace(pending, output)


def main():
    parser = argparse.ArgumentParser(description="Собрать обратимый патч Swift Quit.")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT, help="Путь к выходному ZIP.")
    output = parser.parse_args().output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="swiftquit-build-") as directory:
        root = Path(directory)
        original = unpack_app("Swift.Quit.zip", root / "original")
        tested = unpack_app("Test-SwiftQuit-Patch-3-arm64.zip", root / "tested")
        sign_test_app(tested)
        old_state, packed = make_payload(original, tested)
        write_archive(output, old_state, packed)
    print(output)


if __name__ == "__main__":
    main()
