"""Generate InferenceCore_real_tb data: the real Tiny YOLOv2 at 256 x 256 on one val2017 image.

Needs (gitignored, from the existing scripts): models/tiny-yolov2-int8/model_256.bin and
software/golden/layers_256.json (export_ddr.py), the fixed val2017 set
(prepare_val2017.py) and outputs/benchmark-val2017-100/results.json (benchmark_yolo.py).
Writes hardware/sim/real_network/ (gitignored, never committed), formats as gen_net_tests.py:
- mem.hex: @<MIG word> sections: FMAP_A (input map, GUARD after it) through OUTPUT
  (GUARD), and BIAS through the end of WEIGHTS (model_256.bin bytes as placed by export_ddr).
- check.hex: out_base and word count per step; step_NN.hex: int_ref output of step NN.
- image.txt: the image used.
The network is rebuilt from model_256.bin (export_ddr.net_from_ddr) and must give the same
maps as int_ref.run_network on the quantizer files, so the DDR image is what is checked.
Usage: gen_real_tests.py [image index in results.json, default 0]
"""
import json
import sys
from pathlib import Path

import cv2
import numpy as np
import int_ref
import export_ddr
from gen_layer_tests import GUARD

SOFTWARE = Path(__file__).resolve().parents[1]
ROOT = SOFTWARE.parent
OUT = ROOT / 'hardware/sim/real_network'
IMAGES = SOFTWARE / 'models/coco-val2017-fixed100/images'
RESULTS = SOFTWARE / 'outputs/benchmark-val2017-100/results.json'


def write_section(f, base_word, words):
    """Write 8-byte words starting at an even word address as @MIG-word plus 128-bit lines."""
    assert base_word % 2 == 0
    if len(words) % 2:
        words = np.append(words, np.uint64(0))
    f.write(f'@{base_word // 2:x}\n')
    pairs = np.asarray(words, dtype=np.uint64).reshape(-1, 2)
    f.writelines(f'{int(hi):016x}{int(lo):016x}\n' for lo, hi in pairs)


def main():
    """Write the real-network memory image, per-step expected maps and check list."""
    index = int(sys.argv[1]) if len(sys.argv) > 1 else 0
    name = json.loads(RESULTS.read_text())['images'][index]['image']
    image = cv2.imread(str(IMAGES / name))
    layout = json.loads((Path(__file__).parent / 'layers_256.json').read_text())
    regions, steps = layout['regions'], layout['steps']

    net = export_ddr.net_from_ddr(export_ddr.MODEL / 'model_256.bin', layout)
    x = int_ref.preprocess(image)
    out, maps = int_ref.run_layers(x, net)
    ref_out, ref_maps = int_ref.run_network(image)
    assert np.array_equal(x, ref_maps[0]) and all(np.array_equal(a, b) for a, b in zip(maps, ref_maps[1:]))
    assert out.shape == (8, 8, 425)

    OUT.mkdir(parents=True, exist_ok=True)
    start = regions['FMAP_A']['base']
    end = regions['OUTPUT']['base'] + regions['OUTPUT']['words']
    fmaps = np.full(end - start, GUARD, dtype=np.uint64)
    fin = int_ref.pack_fmap(x)
    fmaps[:len(fin)] = fin
    model = np.fromfile(export_ddr.MODEL / 'model_256.bin', dtype='<u8')
    with open(OUT / 'mem.hex', 'w') as f:
        write_section(f, start, fmaps)
        write_section(f, layout['model_bin']['base_word'], model)
    check = []
    for i, (row, y) in enumerate(zip(steps, maps)):
        packed = int_ref.pack_fmap(y)
        (OUT / f'step_{i:02d}.hex').write_text(''.join(f'{int(v):016x}\n' for v in packed))
        check += [row['out_base'], len(packed)]
        print(f'step {i:2d} {"conv" if row["type"] == 0 else "pool"} out {y.shape} '
              f'at {row["out_base"]:#x}, {len(packed)} words')
    (OUT / 'check.hex').write_text(''.join(f'{v:08x}\n' for v in check))
    (OUT / 'image.txt').write_text(name + '\n')
    print(f'image {name}; wrote {OUT}')


if __name__ == '__main__':
    main()
