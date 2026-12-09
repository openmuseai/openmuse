import importlib.util
from pathlib import Path
import struct
import tempfile
import unittest
import warnings
from zipfile import ZipFile

spec = importlib.util.spec_from_file_location(
    "mobile_package", Path(__file__).with_name("verify-mobile-package.py"))
mobile_package = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mobile_package)


def shared_library(machine=183):
    header = bytearray(64)
    header[:6] = b"\x7fELF\x02\x01"
    struct.pack_into("<HH", header, 16, 3, machine)
    return bytes(header)


class MobilePackageTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.apk = Path(directory.name) / "app.apk"
        self.entries = {"lib/arm64-v8a/" + name: shared_library()
                        for name in mobile_package.REQUIRED_LIBRARIES}

    def verify(self, duplicates=()):
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            with ZipFile(self.apk, "w") as package:
                for name, data in [*self.entries.items(), *duplicates]:
                    package.writestr(name, data)
        return mobile_package.verify(self.apk)

    def test_default_composition_does_not_require_legacy_office_libraries(self):
        self.entries["lib/"] = b""
        result = self.verify()
        self.assertEqual(len(result["libraries"]), 5)
        self.assertTrue(result["desktopRuntimeAbsent"])
        self.assertTrue(all(len(item["sha256"]) == 64
                            for item in result["libraries"]))

    def test_each_current_native_library_is_required(self):
        for library in mobile_package.REQUIRED_LIBRARIES:
            with self.subTest(library=library):
                name = "lib/arm64-v8a/" + library
                contents = self.entries.pop(name)
                with self.assertRaisesRegex(ValueError, "Missing required"):
                    self.verify()
                self.entries[name] = contents

    def test_legacy_library_does_not_replace_a_required_current_library(self):
        self.entries.pop("lib/arm64-v8a/libmuse_smart_document.so")
        self.entries["lib/arm64-v8a/libopenmuse_office_docx.so"] = shared_library()
        with self.assertRaisesRegex(ValueError, "Missing required"):
            self.verify()

    def test_wrong_architecture_and_empty_placeholders_are_rejected(self):
        name = "lib/arm64-v8a/libmuse_dataset_core.so"
        for payload in [b"", shared_library(machine=62)]:
            with self.subTest(payload=payload):
                self.entries[name] = payload
                with self.assertRaisesRegex(ValueError, "ELF64 AArch64"):
                    self.verify()

    def test_partial_abis_and_desktop_runtimes_are_rejected(self):
        for path, error in [("lib/x86_64/libflutter.so", "unsupported ABI"),
                            ("assets/node/bin/node", "Desktop runtime"),
                            ("lib/arm64-v8a/libflutter_pty.so", "Desktop runtime")]:
            with self.subTest(path=path):
                self.entries[path] = shared_library()
                with self.assertRaisesRegex(ValueError, error):
                    self.verify()
                self.entries.pop(path)

    def test_duplicate_paths_are_rejected(self):
        name, payload = next(iter(self.entries.items()))
        with self.assertRaisesRegex(ValueError, "duplicate"):
            self.verify([(name, payload)])


if __name__ == "__main__":
    unittest.main()
