#!/usr/bin/env python3
"""Build a package's product so that its running app can reload saved Swift files.

    python3 <MetalGraphics>/Tools/hot-reload-build.py <product> [xcodebuild settings…]

Run it in the package's folder. It builds the product in Debug with Xcode's build system into
`.build/xcode` and prints only errors; the app is `.build/xcode/Build/Products/Debug/<product>`.
docs/HotReload.md. Beside the build it does two things that hot reload needs:

- It keeps the command that compiled each file in `.build/xcode/HotReload/commands.xcactivitylog`.
  A saved file is compiled with it, and Xcode deletes all but its last few logs, and with them the
  commands of every file they did not build.
- It exports the functions that make default arguments (`…A1_`). Swift hides them from everything
  outside the image they are linked into, so a reloaded file that relies on another file's default
  would not load: "symbol not found in flat namespace". The app is then linked again.
"""
import glob
import gzip
import os
import re
import struct
import subprocess
import sys
from concurrent.futures import ProcessPoolExecutor

DERIVED = os.path.join(".build", "xcode")
OBJECTS = os.path.join(DERIVED, "Build", "Intermediates.noindex")
KEPT = os.path.join(DERIVED, "HotReload")
COMMANDS = os.path.join(KEPT, "commands.xcactivitylog")

PRIMARY = re.compile(rb" -primary-file ((?:\\.|[^ \\])+)")
# Default arguments, and the descriptors (conformances, generic metadata) hidden the same way.
HIDDEN = re.compile(rb"\0(_\$s[^\0]*(?:A\d*_|M[cgn]))(?=\0)")
MACHO_64, LC_SYMTAB = 0xFEEDFACF, 2
N_PEXT, N_EXT, N_TYPE, N_SECT, N_NO_DEAD_STRIP = 0x10, 0x01, 0x0E, 0x0E, 0x20


def build(product, settings, *actions):
    result = subprocess.run(
        ["xcodebuild", "-quiet", "-scheme", product, "-configuration", "Debug", "-destination", "platform=macOS",
         "-derivedDataPath", DERIVED, "-skipPackagePluginValidation", "-skipMacroValidation",
         "EMIT_FRONTEND_COMMAND_LINES=YES", "COMPILATION_CACHE_ENABLE_CACHING=NO", *settings, *actions],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    # Xcode calls every command that only warned an error "with exit code 0".
    errors = [line for line in result.stdout.splitlines()
              if "error:" in line and "failed with exit code 0" not in line]
    if result.returncode:
        print("\n".join(dict.fromkeys(errors)) or result.stdout[-4000:])
        sys.exit(result.returncode)


def keep_commands():
    """Merges the logs written since the last time into the kept commands, the newest for each file."""
    since = os.stat(COMMANDS).st_mtime_ns if os.path.exists(COMMANDS) else 0
    logs = [log for log in glob.glob(os.path.join(DERIVED, "Logs", "Build", "*.xcactivitylog"))
            if os.stat(log).st_mtime_ns > since]
    if not logs:
        return
    by_file = {}
    for log in ([COMMANDS] if since else []) + sorted(logs, key=os.path.getmtime):
        with gzip.open(log) as file:
            for line in re.split(rb"[\r\n]+", file.read()):
                if b"swift-frontend -frontend -c " in line and b"builtin-ScanDependencies" not in line \
                        and b"llvmcas://" not in line:
                    # The injector looks for "error:" in what the compiler prints, and a warning
                    # quotes the source: `case .error: …`.
                    if b" -suppress-warnings " not in line:
                        line = line.replace(b" -frontend -c ", b" -frontend -c -suppress-warnings ", 1)
                    for source in PRIMARY.findall(line):
                        by_file[source] = line
    os.makedirs(KEPT, exist_ok=True)
    with gzip.open(COMMANDS + ".new", "wb", compresslevel=3) as file:
        file.write(b"\n".join(dict.fromkeys(by_file.values())) + b"\n")
    os.replace(COMMANDS + ".new", COMMANDS)


def export(path):
    """Whether a function of the object file at `path` was hidden and no longer is."""
    with open(path, "rb") as file:
        data = file.read()
    if len(data) < 32 or struct.unpack_from("<I", data)[0] != MACHO_64:
        return False
    at = 32
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        command, size = struct.unpack_from("<2I", data, at)
        if command == LC_SYMTAB:
            break
        at += size
    else:
        return False
    symbols, count, strings, length = struct.unpack_from("<4I", data, at + 8)
    names = {match.start(1) for match in HIDDEN.finditer(data[strings:strings + length])}
    if not names:
        return False
    hidden = [(symbols + i * 16 + 4, kind, section, flags)
              for i, (name, kind, section, flags, _) in enumerate(
                  struct.iter_unpack("<IBBHQ", data[symbols:symbols + count * 16]))
              if name in names and kind & N_PEXT and kind & N_EXT and kind & N_TYPE == N_SECT]
    if hidden:
        # Written, not mapped: the next build tells the file changed by its date.
        with open(path, "r+b") as file:
            for at, kind, section, flags in hidden:
                file.seek(at)
                file.write(struct.pack("<BBH", kind & ~N_PEXT, section, flags | N_NO_DEAD_STRIP))
    return bool(hidden)


def export_defaults():
    """Exports them in every object file built since the last time. Returns how many files changed."""
    stamp = os.path.join(KEPT, "exported")
    since = os.stat(stamp).st_mtime_ns if os.path.exists(stamp) else 0
    objects = []
    for folder, _, files in os.walk(OBJECTS):
        for name in files:
            path = os.path.join(folder, name)
            if name.endswith(".o") and os.stat(path).st_mtime_ns > since:
                objects.append(path)
    changed = 0
    if objects:
        with ProcessPoolExecutor() as pool:
            changed = sum(pool.map(export, objects, chunksize=32))
    with open(stamp, "w"):
        pass
    return changed


def main():
    if len(sys.argv) < 2 or sys.argv[1].startswith("-"):
        sys.exit(__doc__)
    product, settings = sys.argv[1], sys.argv[2:]
    # Files built before the commands were kept have none: build them once more.
    fresh = os.path.exists(COMMANDS) or not os.path.exists(OBJECTS)
    build(product, settings, *([] if fresh else ["clean"]), "build")
    keep_commands()
    if export_defaults():
        build(product, settings, "build")
        keep_commands()


if __name__ == "__main__":
    main()
