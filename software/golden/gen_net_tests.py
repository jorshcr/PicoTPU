"""Generate InferenceCore_tb fixtures: a reduced Tiny YOLOv2 with the real 15-step structure
(9 convs; maxpool stride 2 after convs 1 to 5, stride 1 after conv 6) at a 32 x 32 input,
with fewer channels and random int8 weights, laid out by export_ddr.py's memory-map rules.

Writes hardware/testbench/data/network/:
- layer_table.mem: export_ddr.py row format, one 160-bit row per step.
- mem.hex: @<MIG word> then 128-bit MIG words from FMAP_A to the end of WEIGHTS: the input
  map, GUARD in the rest of both feature map buffers and OUTPUT, then biases and weights.
- check.hex: two 32-bit values per step: out_base and word count of the step's output.
- step_NN.hex: int_ref's output of step NN in DDR words (16 hex digits per line).
Shifts are chosen per conv on its real input so activations do not all saturate.
"""
from pathlib import Path
import numpy as np
import int_ref
import export_ddr
from gen_layer_tests import GUARD, choose_shift

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'hardware/testbench/data/network'
SIZE = 32
# (Cout, KS, leaky) per conv, and the pool stride after it (0 = no pool)
CONVS = [(16, 3, 1, 2), (24, 3, 1, 2), (32, 3, 1, 2), (40, 3, 1, 2), (48, 3, 1, 2),
         (64, 3, 1, 1), (96, 3, 1, 0), (64, 3, 1, 0), (45, 1, 0, 0)]


def build_net(rng, x, convs=CONVS):
    """Random network steps for input x [H,W,3] from convs (Cout, KS, leaky, pool stride);
    shifts fitted to x. Returns (net, maps)."""
    net, maps = [], []
    cin = x.shape[2]
    for cout, ks, act, pool in convs:
        w = rng.integers(-64, 64, (cout, cin, ks, ks), dtype=np.int8)
        b = rng.integers(-2**12, 2**12, cout).astype(np.int32)
        biased = int_ref.conv_accumulate(x, w) + b.astype(np.int64)
        shift, sat = choose_shift(biased, act)
        net.append({'type': 'conv', 'w': w, 'b': b, 'shift': shift, 'act': bool(act)})
        x = int_ref.conv_layer(x, w, b, shift, act)
        maps.append(x)
        print(f'conv {len(net) - 1:2d}: {x.shape[0]}x{x.shape[1]} {cin}->{cout} KS={ks} '
              f'shift={shift} saturation={100 * sat:.1f}%')
        if pool:
            net.append({'type': 'pool', 'stride': pool})
            x = int_ref.maxpool(x, pool)
            maps.append(x)
        cin = cout
    return net, maps


def main():
    """Build the reduced network, check it against run_layers, and write the fixtures."""
    rng = np.random.default_rng(2028)
    x = rng.integers(0, 65, (SIZE, SIZE, 3)).astype(np.int8)
    net, maps = build_net(rng, x)
    out, run_maps = int_ref.run_layers(x, net)
    assert len(net) == 15 and all(np.array_equal(a, b) for a, b in zip(maps, run_maps))

    layout, model = export_ddr.build(net, 0, SIZE)
    regions, steps = layout['regions'], layout['steps']
    start = regions['FMAP_A']['base']
    words = np.full(layout['model_bin']['base_word'] - start + len(model), GUARD, dtype=np.uint64)
    fin = int_ref.pack_fmap(x)
    words[:len(fin)] = fin
    words[layout['model_bin']['base_word'] - start:] = model
    if len(words) % 2:
        words = np.append(words, np.uint64(0))
    assert (start + len(words)) // 2 <= 65536, 'does not fit the MIG model'

    OUT.mkdir(parents=True, exist_ok=True)
    with open(OUT / 'mem.hex', 'w') as f:
        f.write(f'@{start // 2:x}\n')
        for n in range(len(words) // 2):
            f.write(f'{int(words[2 * n + 1]):016x}{int(words[2 * n]):016x}\n')
    header = ['// Reduced Tiny YOLOv2 32 x 32 layer table; see software/golden/gen_net_tests.py',
              '// fields MSB first: ' + ' '.join(f'{n}[{w}]' for n, w in export_ddr.FIELDS)]
    (OUT / 'layer_table.mem').write_text(
        '\n'.join(header + [export_ddr.mem_line(r) for r in steps]) + '\n')
    check = []
    for i, (row, y) in enumerate(zip(steps, run_maps)):
        packed = int_ref.pack_fmap(y)
        (OUT / f'step_{i:02d}.hex').write_text(''.join(f'{int(v):016x}\n' for v in packed))
        check += [row['out_base'], len(packed)]
        print(f'step {i:2d} {"conv" if row["type"] == 0 else "pool"} out {y.shape} '
              f'at {row["out_base"]:#x}, {len(packed)} words')
    (OUT / 'check.hex').write_text(''.join(f'{v:08x}\n' for v in check))
    print(f'MIG words used: {(start + len(words)) // 2} of 65536')


if __name__ == '__main__':
    main()
