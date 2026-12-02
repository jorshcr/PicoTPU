"""Generate PoolEngine_tb fixtures from int_ref.py.

Writes hardware/testbench/data/pool/<case>/{mem.hex, cfg.hex, expected.hex} and cases.txt,
in the same formats as gen_layer_tests.py:
- mem.hex: @0 then one 128-bit MIG word per line (32 hex digits).
- cfg.hex: one 32-bit hex value per line, in CFG_FIELDS order.
- expected.hex: 8-byte words from check_base for check_words words: the output map plus
  one guard word on each side.
Regions start at odd 8-byte addresses so both halves of a MIG word are exercised. Unused
words hold GUARD, so a stray or missing write shows up as a mismatch.
"""
from pathlib import Path
import numpy as np
import int_ref
from gen_layer_tests import GUARD, place

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'hardware/testbench/data/pool'
CFG_FIELDS = ['H', 'W', 'C', 'stride', 'in_base', 'out_base', 'check_base', 'check_words']

# name, H, W, C, stride, values: 'random' int8, 'extreme' only -128 and 127, 'negative' -128..-1
CASES = [
    ('s2_even', 16, 16, 3, 2, 'random'),
    ('s2_odd_hw', 13, 11, 16, 2, 'random'),
    ('s2_w20', 6, 20, 5, 2, 'random'),
    ('s2_w8_c1', 7, 8, 1, 2, 'random'),
    ('s2_w9', 5, 9, 3, 2, 'random'),
    ('s2_w34_extreme', 10, 34, 16, 2, 'extreme'),
    ('s2_c512', 4, 18, 512, 2, 'random'),
    ('s2_min', 2, 2, 1, 2, 'negative'),
    ('s1_w8', 8, 8, 16, 1, 'negative'),
    ('s1_w13', 5, 13, 3, 1, 'random'),
    ('s1_w13_extreme', 4, 13, 1, 1, 'extreme'),
    ('s1_c512', 8, 8, 512, 1, 'random'),
    ('s1_row', 1, 5, 2, 1, 'negative'),
]


def make_input(rng, h, w, c, values):
    """Input map [H,W,C] int8 for the given value mix."""
    if values == 'extreme':
        return rng.choice(np.array([-128, 127], dtype=np.int8), (h, w, c))
    if values == 'negative':
        return rng.integers(-128, 0, (h, w, c), dtype=np.int8)
    return rng.integers(-128, 128, (h, w, c), dtype=np.int8)


def write_case(name, h, w, c, stride, values, rng):
    """Build one case directory; returns the number of MIG words used."""
    x = make_input(rng, h, w, c, values)
    y = int_ref.maxpool(x, stride)
    fin, fout = int_ref.pack_fmap(x), int_ref.pack_fmap(y)
    (in_base, out_base), end = place([len(fin), len(fout)])

    words = np.full(end + 2, GUARD, dtype=np.uint64)
    words[in_base:in_base + len(fin)] = fin
    if (end + 2) % 2:
        words = np.append(words, np.uint64(GUARD))
    expected = words[out_base - 1:out_base + len(fout) + 1].copy()
    expected[1:1 + len(fout)] = fout

    d = OUT / name
    d.mkdir(parents=True, exist_ok=True)
    with open(d / 'mem.hex', 'w') as f:
        f.write('@0\n')
        for n in range(len(words) // 2):
            f.write(f'{int(words[2 * n + 1]):016x}{int(words[2 * n]):016x}\n')
    cfg = [h, w, c, stride, in_base, out_base, out_base - 1, len(expected)]
    (d / 'cfg.hex').write_text(''.join(f'{v:08x}\n' for v in cfg))
    (d / 'expected.hex').write_text(''.join(f'{int(v):016x}\n' for v in expected))
    return len(words) // 2, y.shape


def main():
    """Generate every case and print its shapes."""
    rng = np.random.default_rng(2027)
    OUT.mkdir(parents=True, exist_ok=True)
    for name, h, w, c, stride, values in CASES:
        mig_words, shape = write_case(name, h, w, c, stride, values, rng)
        assert mig_words <= 65536, f'{name} does not fit the MIG model'
        print(f'{name:15s} {h:3d}x{w:<3d} C={c:4d} stride={stride} -> {shape[0]}x{shape[1]} '
              f'values={values} mig_words={mig_words}')
    (OUT / 'cases.txt').write_text(''.join(c[0] + '\n' for c in CASES))


if __name__ == '__main__':
    main()
