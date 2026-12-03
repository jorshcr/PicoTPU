"""Install and verify the exact Tiny YOLOv2 INT8 bundle used for v1.

Pass the directory holding the released INT8 artifacts. For a 416-only
bundle, pass --size 416. Run software/golden/planar.py after installation
to pack the model for the selected PICOTPU_ARRAY (default 8x8).
"""
import argparse
import hashlib
from pathlib import Path
import shutil

COMMON = {
    'manifest.json': 'e422eb7337e90a1d69e5a8bce6b64f8e18ebac47dc755b65e4d5027bcf208784',
    'weights.int8.bin': '6470f5de17ccdbb0626e1ff90e2185abc5761ab1c03bdac4dc19f0fa78e8dc75',
}
FORMATS = {
    256: '4ec5e016b840dc8e2a681a0b39f16d322ec41ccb3de4b0eaf659e8dba7f9f387',
    416: 'de4854b96f5506fe72c00a5d2d3521aee5ef96aa587af5ed6d5a5afc20f47fe9',
}
BIASES = '5ca7336a2676ce5acf7b978b89869b03f1c45d5b34004f485dc1ab8d2b4083f7'
TARGET = Path(__file__).resolve().parents[1] / 'models/tiny-yolov2-int8'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='directory containing the v1 INT8 model artifacts')
    parser.add_argument('--size', type=int, choices=FORMATS, action='append', help='install only this input size')
    args = parser.parse_args()
    files = dict(COMMON)
    for size in args.size or FORMATS:
        files[f'format-{size}.json'] = FORMATS[size]
        files[f'biases-{size}.int64.bin'] = BIASES
    for name, digest in files.items():
        path = args.source / name
        if not path.is_file():
            parser.error(f'missing model file: {path}')
        with path.open('rb') as stream:
            actual = hashlib.file_digest(stream, 'sha256').hexdigest()
        if actual != digest:
            parser.error(f'SHA-256 mismatch: {path}')
    TARGET.mkdir(parents=True, exist_ok=True)
    for name in files:
        path = args.source / name
        if path.resolve() != (TARGET / name).resolve():
            shutil.copyfile(path, TARGET / name)
    print(f'PASS: verified {len(files)} model files in {TARGET}')


if __name__ == '__main__':
    main()
