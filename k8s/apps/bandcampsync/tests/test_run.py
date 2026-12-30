import io
import os
import signal
import sys
import tempfile
import unittest
import urllib.error
import urllib.parse
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
SCRIPT_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SCRIPT_DIR))

import run  # noqa: E402

TOKEN = "test-token"

# Records that it ran, and what it was given.
RECORD = """
import os, sys
from pathlib import Path
ignores = Path(os.environ["IGNORES_FILE"])
Path(sys.argv[1]).write_text("\\n".join([
    str(ignores),
    ignores.read_text() if ignores.exists() else "<missing>",
    os.environ.get("KUMA_TOKEN", "<unset>"),
]))
"""

# Stops the way BandcampSync does: it catches SIGTERM and exits 0.
WAITS_FOR_SIGTERM = """
import signal, sys, time
signal.signal(signal.SIGTERM, lambda *args: sys.exit(0))
print("ready", flush=True)
time.sleep(30)
"""


class Opener:
    def __init__(self, error=None):
        self.urls = []
        self.error = error

    def __call__(self, url, timeout=None):
        self.urls.append(url)
        if self.error:
            raise self.error(url)
        return io.BytesIO(b'{"ok":true}')

    def query(self):
        assert len(self.urls) == 1, self.urls
        return dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(self.urls[0]).query))


class SigtermOnFirstLine(io.StringIO):
    """Captured output that stops the wrapper once the child has started."""

    sent = False

    def write(self, text):
        written = super().write(text)
        if "ready" in text and not self.sent:
            self.sent = True
            signal.raise_signal(signal.SIGTERM)
        return written


def stub(code, *args):
    return [sys.executable, "-c", code, *map(str, args)]


class RunTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.ignores = self.tmp / "ignores.txt"
        self.ignores.write_text("1546934218  # Artist / Album\n")
        self.marker = self.tmp / "marker"
        self.env = {
            **os.environ,
            "IGNORES_FILE": str(self.ignores),
            "KUMA_URL": "http://kuma.test:3001",
            "KUMA_TOKEN": TOKEN,
        }
        self.env.pop("DRY_RUN", None)
        self.output = io.StringIO()

    def main(self, command, opener):
        with redirect_stdout(self.output), redirect_stderr(self.output):
            return run.main(self.env, command, opener)

    def assert_reported(self, opener, status):
        self.assertTrue(
            opener.urls[0].startswith(f"http://kuma.test:3001/api/push/{TOKEN}?"),
            opener.urls,
        )
        self.assertEqual(opener.query()["status"], status)

    def test_success_reports_up(self):
        opener = Opener()
        self.assertEqual(self.main(stub("print('done')"), opener), 0)
        self.assert_reported(opener, "up")
        self.assertIn("done", self.output.getvalue())

    def test_nonzero_exit_reports_down(self):
        opener = Opener()
        self.assertEqual(self.main(stub("raise SystemExit(1)"), opener), 1)
        self.assert_reported(opener, "down")

    def test_item_errors_report_down(self):
        opener = Opener()
        code = "import sys; print('x sync [WARNING] Sync completed with 2 error(s):', file=sys.stderr)"
        self.assertEqual(self.main(stub(code), opener), 1)
        self.assert_reported(opener, "down")
        self.assertIn("Sync completed with 2 error(s):", self.output.getvalue())

    def test_unsaved_skip_list_reports_down(self):
        opener = Opener()
        code = "print('[ERROR] Error while adding 1 to the ignores.txt file: disk full')"
        self.assertEqual(self.main(stub(code), opener), 1)
        self.assert_reported(opener, "down")

    def test_refuses_without_ignore_file(self):
        self.ignores.unlink()
        opener = Opener()
        self.assertEqual(self.main(stub(RECORD, self.marker), opener), 1)
        self.assertFalse(self.marker.exists())
        self.assertFalse(self.ignores.exists())
        self.assert_reported(opener, "down")

    def test_refuses_ignore_file_without_ids(self):
        self.ignores.write_text("# only comments\n\n")
        opener = Opener()
        self.assertEqual(self.main(stub(RECORD, self.marker), opener), 1)
        self.assertFalse(self.marker.exists())
        self.assert_reported(opener, "down")

    def test_dry_run_leaves_ignore_file_alone(self):
        self.ignores.unlink()
        self.env["DRY_RUN"] = "1"
        opener = Opener()
        self.assertEqual(self.main(stub(RECORD, self.marker), opener), 0)
        used, content, _ = self.marker.read_text().split("\n", 2)
        self.assertNotEqual(Path(used), self.ignores)
        self.assertEqual(content, "<missing>")
        self.assertFalse(self.ignores.exists())
        self.assertEqual(opener.urls, [])

    def test_dry_run_uses_existing_ignores(self):
        self.env["DRY_RUN"] = "true"
        opener = Opener()
        self.assertEqual(self.main(stub(RECORD, self.marker), opener), 0)
        used, content = self.marker.read_text().split("\n", 1)
        self.assertNotEqual(Path(used), self.ignores)
        self.assertTrue(content.startswith("1546934218  # Artist / Album\n"), content)
        self.assertEqual(opener.urls, [])

    def test_child_does_not_get_the_token(self):
        self.assertEqual(self.main(stub(RECORD, self.marker), Opener()), 0)
        self.assertTrue(self.marker.read_text().endswith("<unset>"))

    def test_command_that_cannot_start_reports_down(self):
        opener = Opener()
        self.assertEqual(self.main([str(self.tmp / "no-such-program")], opener), 1)
        self.assert_reported(opener, "down")

    def test_sigterm_reaches_child_and_reports_down(self):
        self.output = SigtermOnFirstLine()
        previous = signal.getsignal(signal.SIGTERM)
        opener = Opener()
        self.assertEqual(self.main(stub(WAITS_FOR_SIGTERM), opener), 1)
        self.assert_reported(opener, "down")
        self.assertIn("stopped", opener.query()["msg"])
        self.assertEqual(signal.getsignal(signal.SIGTERM), previous)

    def test_files_are_group_writable(self):
        with mock.patch.object(run.os, "umask") as umask:
            self.main(stub("pass"), Opener())
        umask.assert_called_once_with(0o002)

    def test_kuma_down_does_not_fail_sync(self):
        opener = Opener(error=lambda url: urllib.error.URLError("refused"))
        self.assertEqual(self.main(stub("pass"), opener), 0)
        self.assertIn("warning", self.output.getvalue().lower())

    def test_token_never_printed(self):
        opener = Opener(error=lambda url: ValueError(f"cannot open {url}"))
        self.assertEqual(self.main(stub("pass"), opener), 0)
        self.assertEqual(len(opener.urls), 1)
        self.assertNotIn(TOKEN, self.output.getvalue())

    def test_script_survives_helm_templating(self):
        # app-template runs ConfigMap data through Helm's tpl.
        self.assertNotIn("{{", (SCRIPT_DIR / "run.py").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
