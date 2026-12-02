"""Read the camera frame and the prepared network input from DDR over fpga_link and save both.

camera_test_top: BTNC (or --capture, which sends START) captures a frame into the FRAME region,
BTNU runs FramePrep into the network input map. This script reads:
- FRAME: 640 x 480 RGB565 (int_ref.unpack_frame), saved as frame.png (8 bits per channel by bit
  replication, as FramePrep expands it);
- the network input: 256 x 256 x 3 int8 at 6 fractional bits (int_ref.unpack_fmap), saved as
  prepped.png (scaled 0..64 -> 0..255), and compared word by word with
  int_ref.frame_prep(frame) computed from the frame just read.
Usage: show_frame.py --port PORT [--capture] [--out DIR]   (or --loopback-sim for a dry run)
"""
import argparse
import sys
import time
from pathlib import Path

import cv2
import numpy as np

import fpga_link as fl

sys.path.insert(0, str(fl.SOFTWARE / 'golden'))
import int_ref                                      # noqa: E402

STATUS_BITS = ['calib_done', 'sccb_done', 'frame_captured', 'frame_prepared', 'capture_error']


def decode_camera_status(byte):
    """camera_test_top STATUS byte -> dict of its five flags."""
    return {name: bool(byte >> i & 1) for i, name in enumerate(STATUS_BITS)}


def read_frame(link, layout):
    """FRAME region -> uint16 [480, 640] RGB565."""
    region = layout['regions']['FRAME']
    return int_ref.unpack_frame(np.frombuffer(fl.read_block(link, region['base'], 76800), '<u8'))


def read_prepped(link, layout):
    """Network input region -> (int8 [256, 256, 3], raw uint64 words)."""
    i = layout['input']
    words = np.frombuffer(fl.read_block(link, i['base'], -(-i['W'] // 8) * i['H'] * i['C']), '<u8')
    return int_ref.unpack_fmap(words, i['H'], i['W'], i['C']), words


def frame_to_bgr(frame):
    """uint16 RGB565 [H, W] -> uint8 BGR [H, W, 3] by bit replication."""
    p = frame.astype(np.int64)
    r5, g6, b5 = p >> 11, (p >> 5) & 63, p & 31
    return np.stack([(b5 << 3) | (b5 >> 2), (g6 << 2) | (g6 >> 4), (r5 << 3) | (r5 >> 2)],
                    axis=-1).astype(np.uint8)


def capture(link, timeout_s=2.0):
    """Send START (captures a frame on camera_test_top) and wait for the captured flag."""
    fl.start(link)
    t0 = time.monotonic()
    while time.monotonic() - t0 < timeout_s:
        s = decode_camera_status(fl.status(link))
        if s['frame_captured']:
            return s
        time.sleep(0.02)
    raise fl.LinkError('no captured frame within the timeout')


def show(link, out_dir, layout=None):
    """Read both regions, save frame.png and prepped.png in out_dir; returns True if the
    prepared input matches int_ref.frame_prep of the frame."""
    layout = layout or fl.load_layout()
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    frame = read_frame(link, layout)
    cv2.imwrite(str(out_dir / 'frame.png'), frame_to_bgr(frame))
    x, words = read_prepped(link, layout)
    cv2.imwrite(str(out_dir / 'prepped.png'),
                (x.astype(np.int64) * 255 // 64).clip(0, 255)[..., ::-1].astype(np.uint8))
    want = int_ref.pack_fmap(int_ref.frame_prep(frame))
    bad = int(np.count_nonzero(want != words))
    print(f'saved {out_dir / "frame.png"} (640x480) and {out_dir / "prepped.png"} (256x256)')
    print(f'prepared input vs int_ref.frame_prep(frame): {bad} of {len(want)} words differ'
          + ('' if bad else ' (bit-exact)'))
    return bad == 0


def main():
    """Command line front end."""
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    p.add_argument('--port')
    p.add_argument('--baud', type=int, default=fl.DEFAULT_BAUD)
    p.add_argument('--loopback-sim', action='store_true', help='BridgeModel, no hardware')
    p.add_argument('--capture', action='store_true', help='send START and wait for a frame first')
    p.add_argument('--out', default='camera_out')
    args = p.parse_args()
    if not args.loopback_sim and not args.port:
        p.error('--port is required without --loopback-sim')
    link = fl.open_link(args)
    s = fl.status(link)
    print(f'STATUS {s:#04x} {decode_camera_status(s)}')
    if args.capture:
        print(f'captured: {capture(link)}')
    sys.exit(0 if show(link, args.out) else 1)


if __name__ == '__main__':
    main()
