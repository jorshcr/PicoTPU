"""Loopback-sim tests for demo.py (no hardware): SystemModel plays system_top.

Run: software/.venv/bin/python software/host/test_demo.py
"""
import subprocess
import sys
import tempfile
from pathlib import Path

import cv2
import numpy as np

import demo
import fpga_link as fl

HERE = Path(__file__).resolve().parent
IMAGE = fl.SOFTWARE / 'models/coco-val2017-fixed100/images/000000005529.jpg'


def test_status():
    """STATUS byte decoding matches SystemController's layout."""
    assert fl.decode_status(0x00)['state'] == 'INIT'
    s = fl.decode_status(0xC7)
    assert s['state'] == 'CAPTURED' and s['frame_ready'] and s['model_loaded'] and not s['done']
    s = fl.decode_status(0x52)
    assert s['state'] == 'READY' and s['done'] and not s['error']
    s = fl.decode_status(0x6F)
    assert s['error'] and s['error_step'] == fl.CAPTURE_ERROR_STEP and s['state'] == 'READY'
    assert 'network error at step 3' in demo.describe(0x63)
    print('PASS status: STATUS byte decoding (states, done, error step, capture error)')


def test_upload_run_offline():
    """upload (verified) + MODEL_LOADED, run over the UART, detections drawn, offline MATCH;
    then one corrupted weight word makes the offline check report a mismatch."""
    frame = demo.sim_frame(IMAGE if IMAGE.exists() else None)
    link = demo.SystemModel(frame)
    layout = fl.load_layout()
    try:
        demo.run(link, tempfile.mkdtemp(), show=False)
        raise AssertionError('run before MODEL_LOADED must be refused')
    except fl.LinkError as e:
        assert 'no model' in str(e)
    demo.upload(link, demo.MODEL_DIR / 'model_256.bin', verify=True)
    assert link.start_modes == [demo.MODE_MODEL_LOADED]
    net = demo.int_ref.load_quantized(demo.MODEL_DIR)
    with tempfile.TemporaryDirectory() as d:
        preds = demo.run(link, d, check=True, show=False, net=net)
        assert link.start_modes[-2:] == [demo.MODE_CAPTURE, demo.MODE_RUN]
        out = np.load(Path(d) / 'output.npy')
        ok, message = demo.compare_offline(np.load(Path(d) / 'frame.npy'), out, net)
        assert ok and message == 'MATCH', message
        assert cv2.imread(str(Path(d) / 'detections.png')).shape == (480, 640, 3)
        if IMAGE.exists():
            assert preds, 'no detections on the val2017 image'
            want, _ = demo.int_ref.run_network(frame, net)
            assert demo.detections(want, demo.show_frame.frame_to_bgr(frame), demo.output_fractional_bits()) == preds

        # Corrupt one weight word of conv 0 on the board, run again: offline check must fail
        w0 = layout['steps'][0]['w_base']
        link.mem[8 * w0] ^= 0x40
        demo.run(link, d, show=False)
        ok, message = demo.compare_offline(np.load(Path(d) / 'frame.npy'), np.load(Path(d) / 'output.npy'), net)
        assert not ok and message.startswith('MISMATCH') and 'first at index' in message, message
    print(f'PASS demo: upload, MODEL_LOADED, capture + run, {len(preds)} detections drawn, offline MATCH; '
          f'corrupted weight -> "{message[:60]}..."')


def test_button():
    """run --button waits for the board's button, then reads results."""
    link = demo.SystemModel(demo.sim_frame())
    link._put(fl.load_layout()['model_bin']['base_word'], np.fromfile(demo.MODEL_DIR / 'model_256.bin', '<u8'))
    link.on_start(demo.MODE_MODEL_LOADED)
    link.press_button()
    with tempfile.TemporaryDirectory() as d:
        demo.run(link, d, button=True, show=False)
        assert (Path(d) / 'output.npy').exists()
    assert demo.MODE_RUN not in link.start_modes and demo.MODE_CAPTURE not in link.start_modes
    print('PASS button: run --button waits for BTNU on the board, no START sent')


def test_cli():
    """The command line runs upload --fast, run --check and offline against --loopback-sim."""
    with tempfile.TemporaryDirectory() as d:
        def cli(*args):
            r = subprocess.run([sys.executable, str(HERE / 'demo.py'), *args], capture_output=True, text=True)
            assert r.returncode == 0, r.stdout + r.stderr
            return r.stdout
        assert 'model loaded' in cli('--loopback-sim', 'upload', '--fast')
        text = cli('--loopback-sim', 'run', '--check', '--no-show', '--out', d)
        assert 'MATCH' in text and 'inference time' in text, text
        assert cli('offline', '--out', d).strip() == 'MATCH'
    print('PASS cli: upload --fast, run --check, offline with --loopback-sim')


def main():
    """Run every test."""
    for test in (test_status, test_upload_run_offline, test_button, test_cli):
        test()
    print('PASS: demo.py loopback-sim tests')


if __name__ == '__main__':
    main()
