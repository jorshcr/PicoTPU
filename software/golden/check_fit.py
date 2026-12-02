"""Check that the quantized Tiny YOLOv2 (256 x 256) fits the hardware number formats.

Reads models/tiny-yolov2-int8/{manifest.json, format-256.json, biases-256.int64.bin,
weights.int8.bin}. For each of the 9 conv layers prints the requantization right shift,
the bias range, the quantizer's proven-safe accumulator width, and the actual max
|accumulator + bias| over the 64 calibration images, computed with int_ref (exact sums,
no wrap). Also checks the sizes the RTL supports (Cin, Cout <= 1024, K_WORDS <= 9216).

Hardware limits checked: shift in 0..15 (4-bit PostProcessor field), bias in int32,
accumulator + bias in int32 (the MAC accumulator wraps at 32 bits).
Exit status 1 if any layer fails.
"""
import json
import sys
from pathlib import Path

import cv2
import numpy as np
import int_ref

SOFTWARE = Path(__file__).resolve().parents[1]
MODEL = SOFTWARE / 'models/tiny-yolov2-int8'
CALIB = SOFTWARE / 'models/coco128-samples/coco128/images/train2017'
INT32_MIN, INT32_MAX = -(1 << 31), (1 << 31) - 1


def requantize_any(v, shift, act):
    """int_ref.requantize without the 0..15 check, so the network can still run if a shift
    is out of range (valid while 20 + shift >= 1)."""
    if 0 <= shift <= 15:
        return int_ref.requantize(v, shift, act)
    neg = v < 0
    mag = np.abs(v).astype(np.int64)
    prod = mag * np.where(neg & bool(act), int_ref.LEAKY_Q20, int_ref.ONE_Q20)
    total = 20 + shift
    whole = prod >> total
    guard = (prod >> (total - 1)) & 1
    sticky = (prod & ((1 << (total - 1)) - 1)) != 0
    r = whole + (guard & (sticky | (whole & 1)))
    return np.where(neg, -np.minimum(r, 128), np.minimum(r, 127)).astype(np.int8)


def layer_specs():
    """Per conv layer: weights [Cout,Cin,KS,KS] int8, bias int64, shift, act, pool, safe bits."""
    manifest = json.loads((MODEL / 'manifest.json').read_text())
    formats = json.loads((MODEL / 'format-256.json').read_text())
    weights = np.fromfile(MODEL / 'weights.int8.bin', dtype=np.int8)
    biases = np.fromfile(MODEL / 'biases-256.int64.bin', dtype='<i8')
    specs = []
    for m, f in zip(manifest['layers'], formats['layers']):
        o = f['bias_offset_bytes'] // 8
        specs.append({'w': weights[m['offset_bytes']:m['offset_bytes'] + m['bytes']].reshape(m['shape']),
                      'b': biases[o:o + f['bias_count']], 'shift': f['requantization_right_shift'],
                      'act': m['activation'] == 'leaky', 'pool': m['pool'],
                      'safe_bits': f['safe_accumulator_bits']})
    return specs, manifest['calibration_images']


def peak_accumulators(specs, files):
    """Max |exact accumulator + bias| per layer over the images (run through int_ref)."""
    peaks = np.zeros(len(specs), dtype=np.int64)
    for file in files:
        x = int_ref.preprocess(cv2.imread(str(CALIB / file)))
        for i, s in enumerate(specs):
            v = int_ref.conv_sums(x, s['w']) + s['b']
            peaks[i] = max(peaks[i], int(np.abs(v).max()))
            x = requantize_any(v, s['shift'], s['act'])
            if s['pool']:
                x = int_ref.maxpool(x, int(s['pool']['stride']))
    return peaks


def main():
    """Print the fit table and return the process exit status."""
    specs, calib = layer_specs()
    peaks = peak_accumulators(specs, calib)
    failures = []
    print(f'{"layer":>5} {"Cout,Cin,KS":>14} {"K":>5} {"shift":>5} {"bias min":>9} {"bias max":>9} '
          f'{"safe bits":>9} {"max |acc+b|":>12} {"bits":>4}  result')
    for i, (s, peak) in enumerate(zip(specs, peaks)):
        cout, cin, ks, _ = s['w'].shape
        k = ks * ks * cin
        problems = []
        if not 0 <= s['shift'] <= 15:
            problems.append(f'shift {s["shift"]} outside 0..15')
        if s['b'].min() < INT32_MIN or s['b'].max() > INT32_MAX:
            problems.append('bias outside int32')
        if peak > INT32_MAX:
            problems.append(f'accumulator {peak} exceeds int32')
        if cin > 1024 or cout > 1024 or k > 9216:
            problems.append('size beyond RTL limits')
        failures += [f'layer {i}: {p}' for p in problems]
        print(f'{i:>5} {f"{cout},{cin},{ks}":>14} {k:>5} {s["shift"]:>5} {int(s["b"].min()):>9} '
              f'{int(s["b"].max()):>9} {s["safe_bits"]:>9} {int(peak):>12} {1 + int(peak).bit_length():>4}  '
              f'{"; ".join(problems) or "ok"}')
    print(f'calibration images: {len(calib)}')
    if failures:
        print('FAIL\n' + '\n'.join(failures))
        return 1
    print('PASS: every layer fits (shift 0..15, int32 bias, int32 accumulator, RTL sizes)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
