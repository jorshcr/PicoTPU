"""FramePrep_tb data from a real val2017 image (no data is committed: COCO-derived).

Converts the first image of the fixed 100-image val2017 set to a 640 x 480 RGB565 frame
(int_ref.bgr_to_rgb565), and writes to hardware/sim/camera/ (gitignored):
- frame.hex: the 76800 frame words (int_ref.pack_frame), 16 hex digits per line.
- expected.hex: the 24576 input-map words int_ref.pack_fmap(int_ref.frame_prep(frame)).
- frame.png and prepped.png: what the two look like, for a visual check.
Run: software/.venv/bin/python software/golden/gen_camera_tests.py [image name]
"""
import sys
from pathlib import Path

import cv2
import numpy as np

import int_ref

SOFTWARE = Path(__file__).resolve().parents[1]
IMAGES = SOFTWARE / 'models/coco-val2017-fixed100/images'
OUT = SOFTWARE.parent / 'hardware/sim/camera'


def write_words(path, words):
    """uint64 words -> one 16-digit hex word per line."""
    path.write_text(''.join(f'{int(w):016x}\n' for w in words))


def main():
    """Write the frame and its expected network input."""
    name = sys.argv[1] if len(sys.argv) > 1 else sorted(p.name for p in IMAGES.glob('*.jpg'))[0]
    image = cv2.imread(str(IMAGES / name))
    if image is None:
        raise SystemExit(f'cannot read {IMAGES / name}')
    frame = int_ref.bgr_to_rgb565(image)
    x = int_ref.frame_prep(frame)
    OUT.mkdir(parents=True, exist_ok=True)
    write_words(OUT / 'frame.hex', int_ref.pack_frame(frame))
    write_words(OUT / 'expected.hex', int_ref.pack_fmap(x))
    p = frame.astype(np.int64)
    rgb = np.stack([(p >> 11) << 3, ((p >> 5) & 63) << 2, (p & 31) << 3], axis=-1)
    cv2.imwrite(str(OUT / 'frame.png'), rgb[..., ::-1].astype(np.uint8))
    cv2.imwrite(str(OUT / 'prepped.png'), (x.astype(np.int64) * 255 // 64)[..., ::-1].astype(np.uint8))
    print(f'{name}: wrote {OUT}')


if __name__ == '__main__':
    main()
