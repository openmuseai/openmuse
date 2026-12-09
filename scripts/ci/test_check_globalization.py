"""Protocol dispositions must never exempt new endpoints or locale branches."""
from contextlib import redirect_stderr
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import check_globalization as gate


class GlobalizationBoundaryTest(unittest.TestCase):
    def test_disposition_is_bounded_by_file_literal_and_count(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / 'app').mkdir()
            baseline = root / 'baseline.json'
            baseline.write_text(json.dumps({'findings': [{
                'file': 'app/server.mjs', 'rule': 'absolute-url',
                'value': 'http://local', 'count': 1,
            }]}))
            with patch.object(gate, 'ROOT', root), patch.object(gate, 'BASELINE', baseline), \
                    patch.object(gate, 'SOURCE_ROOTS', ('app',)), redirect_stderr(io.StringIO()):
                server = root / 'app/server.mjs'
                server.write_text("new URL(path, 'http://local');")
                self.assertEqual(gate.main(), 0)
                for source in [
                    "fetch('https://unreviewed.example.test');",
                    "new URL(path, 'http://local'); new URL(other, 'http://local');",
                    "locale.languageCode == 'zh' ? chinese : english;",
                ]:
                    server.write_text(source)
                    self.assertEqual(gate.main(), 1)
                server.unlink()
                (root / 'app/other.mjs').write_text("new URL(path, 'http://local');")
                self.assertEqual(gate.main(), 1)


if __name__ == '__main__':
    unittest.main(argv=['test_check_globalization'])
