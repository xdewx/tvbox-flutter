"""Run against the Linux release build of linux_download_probe.dart under Xvfb."""
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

from linux_download_regression import read_marker


class InterruptedCleanup(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.support = self.root / "data" / "tvbox_flutter"
        self.offline = self.support / "offline"
        self.offline.mkdir(parents=True)
        self.table = self.support / "download-state" / "jobs.json"
        self.fixture = Path("test/fixtures/offline-bars.mp4").read_bytes()
        self.keep = self.offline / "1790000000000001.mp4"
        self.keep.write_bytes(self.fixture)
        self.keep_row = self.row(self.keep.stem, "keep", "movie.mp4")
        self.keep_row.update(status="completed", path=str(self.keep))
        self.calls = 0
        self.seed()

    @staticmethod
    def row(job_id, title, resource):
        return dict(
            id=job_id,
            title=title,
            url="https://media.example/" + resource,
            source="fixture",
            status="downloading",
            path=None,
            savedAt="2026-01-01T00:00:00Z",
        )

    def seed(self, *rows):
        prefs = {
            "flutter.download_jobs": [json.dumps(row) for row in (self.keep_row, *rows)]
        }
        (self.support / "shared_preferences.json").write_text(json.dumps(prefs))

    def launch(self, role):
        self.calls += 1
        signals = self.root / str(self.calls)
        signals.mkdir()
        env = dict(
            os.environ,
            TVBOX_PROBE_DIR=str(signals),
            XDG_DATA_HOME=str(self.root / "data"),
            XDG_CONFIG_HOME=str(self.root / "config"),
            XDG_CACHE_HOME=str(self.root / "cache"),
        )
        proc = subprocess.Popen([BINARY, role], env=env, stdout=subprocess.DEVNULL)
        self.addCleanup(self.stop, proc)
        return signals, proc

    @staticmethod
    def stop(proc):
        if proc.poll() is None:
            proc.kill()
        proc.wait(timeout=10)

    def rows(self):
        return json.loads(self.table.read_text())

    def job(self, title):
        return next(row for row in self.rows() if row["title"] == title)

    def restart_twice(self, title, target):
        for _ in range(2):
            signals, cold = self.launch("cold")
            self.assertEqual(
                read_marker(signals, "cold-start", cold),
                {"keep": "completed", title: "failed"},
            )
            self.assertEqual(read_marker(signals, "cold-media", cold), [str(self.keep)])
            self.assertIn("中断", read_marker(signals, "cold-errors", cold)[title])
            (signals / "close-cold").touch()
            self.assertEqual(cold.wait(timeout=10), 0)
            self.assertEqual(len(self.rows()), 2)
            self.assertIsNone(self.job(title)["path"])
            self.assertEqual(self.job("keep"), self.keep_row)
            self.assertEqual(self.keep.read_bytes(), self.fixture)
            self.assertFalse(target.exists(), f"{target.name} remains after cold start")

    def test_recovery_process_killed_mid_delete(self):
        signals, owner = self.launch("many-hls")
        read_marker(signals, "waiting", owner)
        partial = self.offline / self.job("HLS")["id"]
        total = len(os.listdir(partial))
        self.assertEqual(total, 4096)
        self.stop(owner)
        _, recovery = self.launch("cold")
        deadline = time.monotonic() + 20
        while len(os.listdir(partial)) == total:
            self.assertLess(time.monotonic(), deadline)
            time.sleep(0.001)
        self.stop(recovery)
        remaining = len(os.listdir(partial))
        self.assertTrue(0 < remaining < total, remaining)
        self.assertEqual(self.job("HLS")["status"], "failed")
        print(f"recovery killed with {remaining}/{total} remaining", flush=True)
        self.restart_twice("HLS", partial)

    def test_legacy_numeric_hls(self):
        job_id = "1790000000000002"
        partial = self.offline / job_id
        partial.mkdir()
        (partial / "segment_00000.ts").write_bytes(b"partial")
        self.seed(self.row(job_id, "legacy", "index.m3u8"))
        self.restart_twice("legacy", partial)

    def test_mp4_written_before_completed_record(self):
        signals, owner = self.launch("hold-mp4")
        read_marker(signals, "waiting", owner)
        target = self.offline / (self.job("MP4")["id"] + ".mp4")
        # The transfer is outside the table lock. Hold back the completed row.
        with (self.table.parent / "table.lock").open("a") as lock:
            fcntl.lockf(lock, fcntl.LOCK_EX)
            (signals / "release-mp4").touch()
            deadline = time.monotonic() + 10
            while not target.exists() or target.read_bytes() != self.fixture:
                self.assertLess(time.monotonic(), deadline)
                time.sleep(0.005)
            self.assertEqual(self.job("MP4")["status"], "downloading")
            self.stop(owner)
        self.restart_twice("MP4", target)


if __name__ == "__main__":
    BINARY = Path(sys.argv.pop(1)).resolve(strict=True)
    unittest.main()
