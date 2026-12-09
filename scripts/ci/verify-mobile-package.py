#!/usr/bin/env python3
"""Check the native closure of the default arm64 Mobile composition."""
import argparse
import hashlib
import json
import re
import struct
from pathlib import Path
from zipfile import BadZipFile, ZipFile


REQUIRED_LIBRARIES = (
    "libflutter.so",
    "libmuse_smart_document.so",
    "libmuse_dataset_core.so",
    "libmuse_appflowy_realtime.so",
    "libopenmuse_paired_relay.so",
)
DESKTOP_RUNTIME = re.compile(
    r"(^|/)(node|helix|pty)(/|$)|libnode|flutter_pty", re.IGNORECASE
)


def verify(apk):
    libraries = []
    with ZipFile(apk) as package:
        entries = package.infolist()
        names = [entry.filename for entry in entries]
        if len(names) != len(set(names)):
            raise ValueError("APK contains duplicate entries")
        if any(DESKTOP_RUNTIME.search(name) for name in names):
            raise ValueError("Mobile artifact contains a Desktop runtime")
        if any(not entry.is_dir() and entry.filename.startswith("lib/")
               and entry.filename.split("/")[1] != "arm64-v8a"
               for entry in entries):
            raise ValueError("Mobile artifact advertises an unsupported ABI")
        for library in REQUIRED_LIBRARIES:
            path = "lib/arm64-v8a/" + library
            if path not in names:
                raise ValueError("Missing required Mobile native library: " + path)
            entry = package.getinfo(path)
            with package.open(entry) as stream:
                header = stream.read(64)
                if (len(header) != 64 or header[:6] != b"\x7fELF\x02\x01"
                        or struct.unpack_from("<HH", header, 16) != (3, 183)):
                    raise ValueError("Expected an ELF64 AArch64 shared library: " + path)
                checksum = hashlib.sha256(header)
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    checksum.update(chunk)
            libraries.append({"path": path, "size": entry.file_size,
                              "sha256": checksum.hexdigest()})
    return {"schema": "openmuse.mobile-package-check/1", "abi": "arm64-v8a",
            "libraries": libraries, "desktopRuntimeAbsent": True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", type=Path, required=True)
    args = parser.parse_args()
    try:
        result = verify(args.apk)
    except (OSError, BadZipFile, ValueError) as error:
        parser.exit(1, str(error) + "\n")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
