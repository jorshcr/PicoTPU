"""Data for hardware/testbench/PlanarNetwork<SIZE>_tb.sv: the real network on the board's
layer table (hardware/rtl/planar_network_<SIZE>.mem), DDR loaded the way the PC and the camera
load it on PicoTPU_Top (planar.py model image segments, camera_prep of a val2017 frame at MAP_A).

Writes hardware/testbench/data/planar_<SIZE>/ (generated, not committed; 25 MB at 256,
about 30 MB at 416):
  ddr.hex      $readmemh image of 128-bit MIG words (@ address lines, word = byte // 16)
  steps.txt    per step: output byte base, H, W, C
  stepN.bin    int_ref's output of step N, int8 [C][H][W]
Run: software/.venv/bin/python software/golden/gen_planar_tests.py [--size 256|416]
"""
import argparse

import cv2
import numpy as np

import int_ref
import planar

IMAGE = planar.SOFTWARE / 'models/coco-val2017-fixed100/images/000000005529.jpg'


def hex_lines(addr, data):
    """$readmemh lines for data at byte address addr (16-byte aligned), 128-bit words."""
    data = bytes(data) + bytes(-len(data) % 16)
    yield f'@{addr // 16:x}\n'
    for i in range(0, len(data), 16):
        yield data[i:i + 16][::-1].hex() + '\n'


def main():
    """Write the testbench data."""
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    p.add_argument('--size', type=int, choices=planar.SIZES, default=256)
    SIZE = p.parse_args().size
    OUT = planar.HARDWARE / f'testbench/data/planar_{SIZE}'
    OUT.mkdir(parents=True, exist_ok=True)
    net = int_ref.load_quantized(planar.MODEL_DIR, SIZE)
    frame = int_ref.bgr_to_rgb565(cv2.imread(str(IMAGE)))[:SIZE, :SIZE]
    x = planar.camera_prep(frame)
    rows, weights, biases, _ = planar.build(net, SIZE)
    assert rows == planar.read_table(planar.table_file(SIZE)), 'export differs from the board table'
    with open(OUT / 'ddr.hex', 'w') as f:
        f.writelines(hex_lines(planar.MAP_A, planar.pack_planar(x)))
        f.writelines(hex_lines(planar.WEIGHT_BASE, weights))
        f.writelines(hex_lines(planar.BIAS_BASE, biases))
    with open(OUT / 'steps.txt', 'w') as f:
        for i, (row, step) in enumerate(zip(rows, net)):
            x = int_ref.run_layers(x, [step])[0]
            h, w, c = x.shape
            f.write(f'{row["out"]} {h} {w} {c}\n')
            x.transpose(2, 0, 1).tofile(OUT / f'step{i}.bin')
    print(f'wrote {OUT} ({IMAGE.name}, {len(rows)} steps)')


if __name__ == '__main__':
    main()
