"""Loopback-sim tests for demo.py (no hardware): SystemModel plays PicoTPU_Top's
system_controller and peripherals.

Run: software/.venv/bin/python software/host/test_demo.py
"""
import subprocess
import sys
import tempfile
from pathlib import Path

import cv2
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import demo
from host import fpga_link as fl

HERE = Path(__file__).resolve().parent
IMAGE = fl.SOFTWARE / 'models/coco-val2017-fixed100/images/000000005529.jpg'
quiet = lambda *a: None   # noqa: E731


def model_file(size):
    """The exported model image, generated if missing."""
    path = demo.model_path(size)
    if not path.exists():
        demo.planar.export(size, out=path)
    return path


def test_upload_run_offline(size=416):
    """upload (verified) + START, both button presses, results read and released with START,
    detections drawn, offline MATCH; then one corrupted weight byte on the board makes the
    offline check report a mismatch. The model never sees a READ or WRITE outside the PC's
    DDR windows."""
    frame = demo.sim_frame(size, IMAGE if IMAGE.exists() else None)
    link = demo.SystemModel(frame, size, auto_press=True)
    try:
        demo.run(link, tempfile.mkdtemp(), show=False, prompt=quiet)
        raise AssertionError('run before the model upload must be refused')
    except fl.LinkError as e:
        assert 'no model' in str(e)
    demo.upload(link, model_file(size), verify=True)
    assert link.start_pulses == 1 and link.state == 'WAIT_CAPTURE'
    net = demo.int_ref.load_quantized(demo.MODEL_DIR, size)
    with tempfile.TemporaryDirectory() as d:
        preds = demo.run(link, d, check=True, show=False, net=net, prompt=quiet)
        assert link.presses == 2 and link.start_pulses == 2 and link.state == 'WAIT_CAPTURE'
        out = np.load(Path(d) / 'output.npy')
        grid = size // 32
        assert out.shape == (grid, grid, 425)
        ok, message = demo.compare_offline(np.load(Path(d) / 'frame.npy'), out, net)
        assert ok and message == 'MATCH', message
        assert cv2.imread(str(Path(d) / 'detections.png')).shape == (size, size, 3)
        if IMAGE.exists():
            assert preds, 'no detections on the val2017 image'
            want = demo.reference_output(frame, net)
            assert demo.detections(want, fl.frame_to_bgr(frame), demo.output_fractional_bits(size)) == preds

        # Corrupt one weight byte of conv 0 on the board, run again: offline check must fail
        link.mem[demo.planar.WEIGHT_BASE] ^= 0x40
        demo.run(link, d, show=False, prompt=quiet)
        ok, message = demo.compare_offline(np.load(Path(d) / 'frame.npy'), np.load(Path(d) / 'output.npy'), net)
        assert not ok and message.startswith('MISMATCH') and 'first at index' in message, message
    assert link.blocked_frames == 0
    print(f'PASS demo {size}: upload, START, capture press, run press, {len(preds)} detections drawn, '
          f'offline MATCH; corrupted weight -> "{message[:50]}..."')


def test_failures():
    """A capture abort and a network error are reported and leave the board ready again."""
    link = demo.SystemModel(demo.sim_frame(256), 256, auto_press=True)
    link.load_model(model_file(256))
    link.capture_fails = True
    try:
        demo.capture_and_run(link, prompt=quiet)
        raise AssertionError('capture error not reported')
    except fl.LinkError as e:
        assert 'capture failed' in str(e) and 'camera_error' in str(e), e
    link.run_fails = True
    try:
        demo.capture_and_run(link, prompt=quiet)
        raise AssertionError('network error not reported')
    except fl.LinkError as e:
        assert 'network reported an error' in str(e), e
    with tempfile.TemporaryDirectory() as d:
        demo.run(link, d, show=False, prompt=quiet)
        ok, message = demo.compare_offline(np.load(Path(d) / 'frame.npy'), np.load(Path(d) / 'output.npy'))
        assert ok, message
    assert link.blocked_frames == 0
    print('PASS failures: capture abort (camera_error) and network error reported; next run MATCHes (256)')


def test_cli():
    """upload --fast, run --check and offline through the command line with --loopback-sim."""
    with tempfile.TemporaryDirectory() as d:
        r = subprocess.run([sys.executable, str(HERE.parent / 'demo.py'), '--loopback-sim', 'upload', '--fast'],
                           capture_output=True, text=True)
        assert r.returncode == 0 and 'model_ready' in r.stdout, r.stdout + r.stderr
        r = subprocess.run([sys.executable, str(HERE.parent / 'demo.py'), '--loopback-sim', 'run', '--check',
                            '--no-show', '--out', d], capture_output=True, text=True)
        assert r.returncode == 0 and 'MATCH' in r.stdout, r.stdout + r.stderr
        r = subprocess.run([sys.executable, str(HERE.parent / 'demo.py'), 'offline', '--out', d],
                           capture_output=True, text=True)
        assert r.returncode == 0 and r.stdout.strip() == 'MATCH', r.stdout + r.stderr
    print('PASS cli: upload --fast, run --check, offline with --loopback-sim')


if __name__ == '__main__':
    test_upload_run_offline(416)
    test_upload_run_offline(256)
    test_failures()
    test_cli()
    print('PASS: demo.py loopback-sim tests')
