"""Run from the repository root under Xvfb with the release build of linux_download_probe.dart."""
import json
import os
import subprocess
import sys
import tempfile
import time
from contextlib import ExitStack
from pathlib import Path

from PIL import ImageGrab


def read_marker(root, name, proc):
    path = root / name
    deadline = time.monotonic() + 20
    while not path.exists():
        if proc.poll() is not None or time.monotonic() >= deadline:
            raise RuntimeError(f"{name}: process status {proc.poll()}")
        time.sleep(0.03)
    return json.loads(path.read_text())


def frame_hashes(path):
    result = subprocess.check_output(
        [
            "ffmpeg",
            "-v",
            "error",
            "-i",
            path,
            "-map",
            "0:v:0",
            "-f",
            "framemd5",
            "-",
        ],
        text=True,
    )
    return [
        line.split(",")[-1].strip()
        for line in result.splitlines()
        if not line.startswith("#")
    ]


def capture_frames(output):
    frames = []
    deadline = time.monotonic() + 8
    while len(frames) < 2 and time.monotonic() < deadline:
        image = ImageGrab.grab(xdisplay=os.environ["DISPLAY"]).convert("RGB")
        crop = image.crop((150, 150, 800, 480)).resize((130, 66))
        pixels = list(crop.getdata())
        counts = [
            sum(p[i] > 145 and max(p[i - 1], p[i - 2]) < 95 for p in pixels)
            for i in range(3)
        ]
        if min(counts) > 90 and crop.tobytes() not in frames:
            frames.append(crop.tobytes())
            if output:
                image.save(output / f"offline-frame-{len(frames)}.png")
            time.sleep(0.55)
        time.sleep(0.04)
    assert len(frames) == 2, "no advancing test pattern in PlaybackDialog"


def run(binary, crash, output):
    with tempfile.TemporaryDirectory() as temp, ExitStack() as processes:
        root = Path(temp)
        env = dict(
            os.environ,
            XDG_DATA_HOME=str(root / "data"),
            XDG_CONFIG_HOME=str(root / "config"),
            XDG_CACHE_HOME=str(root / "cache"),
            TVBOX_PROBE_DIR=temp,
            LIBGL_ALWAYS_SOFTWARE="1",
        )

        def launch(role):
            proc = subprocess.Popen([binary, role], env=env, stdout=subprocess.DEVNULL)

            def stop():
                if proc.poll() is None:
                    proc.kill()
                proc.wait()

            processes.callback(stop)
            return proc

        def close(role, proc):
            (root / f"close-{role}").touch()
            assert proc.wait(timeout=10) == 0

        a = launch("A")
        read_marker(root, "waiting", a)
        (partial,) = (root / "data").rglob("segment_00000.ts")
        if crash:
            a.kill()
            a.wait(timeout=10)
        else:
            b = launch("B")
            b_start = read_marker(root, "B-start", b)
            b_end = read_marker(root, "B-finished", b)
            assert (
                b_end == {"status": "completed", "playable": ["MP4"]}
                and partial.exists()
            )
            (root / "fail-segment").touch()
            a_end = read_marker(root, "A-finished", a)
            assert a_end["status"] == "failed"
            close("A", a)
            close("B", b)
        cold = launch("cold")
        states = read_marker(root, "cold-start", cold)
        media = read_marker(root, "cold-media", cold)
        errors = read_marker(root, "cold-errors", cold)
        if crash:
            assert "中断" in errors["HLS"]
            assert states == {"HLS": "failed"} and not media, states
            assert not partial.parent.exists(), "interrupted HLS fragments remain"
            print("owner terminated: cold recovery", states)
        else:
            print(
                "B startup:",
                b_start,
                "cold startup:",
                states,
                "playable:",
                len(media),
                flush=True,
            )
            assert b_start == {"HLS": "downloading"} and states == {
                "HLS": "failed",
                "MP4": "completed",
            }
            assert errors["HLS"] == "下载失败，请检查网络、证书或媒体权限"
            assert errors["MP4"] is None
            (path,) = map(Path, media)
            assert path.is_relative_to(root) and not partial.parent.exists()
            assert list(path.parent.iterdir()) == [path]
            expected = frame_hashes("test/fixtures/offline-bars.mp4")
            assert len(expected) == 6 and frame_hashes(path) == expected
            capture_frames(output)
        close("cold", cold)


if __name__ == "__main__":
    executable = Path(sys.argv[1]).resolve(strict=True)
    screenshots = Path(sys.argv[2]) if len(sys.argv) > 2 else None
    run(executable, False, screenshots)
    run(executable, True, None)
