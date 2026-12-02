"""Generate ConvLayer_tb fixtures from int_ref.py.

Writes hardware/testbench/data/conv_layer/<case>/{mem.hex, cfg.hex, expected.hex} and cases.txt.
- mem.hex: @0 then one 128-bit MIG word per line (32 hex digits), covering every region.
- cfg.hex: one 32-bit hex value per line, in CFG_FIELDS order.
- expected.hex: 8-byte words (16 hex digits) from check_base for check_words words: the
  output region plus one guard word on each side.
Regions start at odd 8-byte addresses so both halves of a MIG word are exercised. Unused
words hold GUARD, so a stray or missing write shows up as a mismatch.
"""
from pathlib import Path
import numpy as np
import int_ref

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'hardware/testbench/data/conv_layer'
GUARD = 0xA5A5_5A5A_C3C3_3C3C
CFG_FIELDS = ['H', 'W', 'Cin', 'Cout', 'k3', 'shift', 'act',
              'in_base', 'out_base', 'w_base', 'b_base', 'check_base', 'check_words']
EXTREMES = np.array([-128, 127, 0, -1], dtype=np.int8)

# name, H, W, Cin, Cout, KS, act, extreme values
CASES = [
    ('rgb_first', 20, 20, 3, 16, 3, 1, False),
    ('odd_dims', 9, 19, 13, 11, 3, 1, False),
    ('pointwise', 6, 10, 20, 21, 1, 0, False),
    ('single_px', 1, 1, 1, 1, 3, 1, False),
    ('exact_block', 5, 8, 9, 8, 3, 1, True),
    ('deep', 3, 13, 600, 12, 3, 1, False),
    ('max_k', 2, 3, 1024, 3, 3, 1, False),
    ('final_1x1', 2, 9, 1024, 9, 1, 0, True),
    ('full_cout', 2, 9, 16, 1024, 1, 1, False),
]


def make_data(rng, h, w, cin, cout, ks, extreme):
    """Random int8 input [H,W,Cin], weights [Cout,Cin,KS,KS] and int32 bias [Cout]."""
    if extreme:
        x = rng.choice(EXTREMES, (h, w, cin))
        wt = rng.choice(EXTREMES, (cout, cin, ks, ks))
    else:
        x = rng.integers(-128, 128, (h, w, cin), dtype=np.int8)
        wt = rng.integers(-64, 64, (cout, cin, ks, ks), dtype=np.int8)
    b = rng.integers(-2**18, 2**18, cout).astype(np.int32)
    if extreme:
        b[0] = np.iinfo(np.int32).min
        b[-1] = np.iinfo(np.int32).max
    return x, wt, b


def choose_shift(biased, act):
    """Smallest shift 0..15 whose saturation rate is within 1% of the rate at shift 15."""
    def rate(s):
        q = int_ref.requantize(biased, s, act)
        return float(np.mean((q == 127) | (q == -128)))
    floor = rate(15)
    for s in range(16):
        if rate(s) <= floor + 0.01:
            return s, rate(s)
    return 15, floor


def place(regions):
    """Assign odd 8-byte base addresses with guard gaps. regions: list of word counts."""
    bases, cursor = [], 2
    for n in regions:
        base = cursor | 1
        bases.append(base)
        cursor = base + n + 3
    return bases, cursor


def write_case(name, h, w, cin, cout, ks, act, extreme, rng):
    """Build one case directory; returns (shift, saturation rate)."""
    x, wt, b = make_data(rng, h, w, cin, cout, ks, extreme)
    acc = int_ref.conv_accumulate(x, wt)
    biased = acc + b.astype(np.int64)
    shift, sat = choose_shift(biased, act)
    y = int_ref.conv_layer(x, wt, b, shift, act)

    fin, fw, fb = int_ref.pack_fmap(x), int_ref.pack_weights(wt), int_ref.pack_bias(b)
    fout = int_ref.pack_fmap(y)
    (in_base, out_base, w_base, b_base), end = place([len(fin), len(fout), len(fw), len(fb)])

    words = np.full(end + 2, GUARD, dtype=np.uint64)
    words[in_base:in_base + len(fin)] = fin
    words[w_base:w_base + len(fw)] = fw
    words[b_base:b_base + len(fb)] = fb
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
    cfg = [h, w, cin, cout, int(ks == 3), shift, act,
           in_base, out_base, w_base, b_base, out_base - 1, len(expected)]
    (d / 'cfg.hex').write_text(''.join(f'{v:08x}\n' for v in cfg))
    (d / 'expected.hex').write_text(''.join(f'{int(v):016x}\n' for v in expected))
    return shift, sat, len(words) // 2


def main():
    """Generate every case and print its shift and saturation rate."""
    rng = np.random.default_rng(2026)
    OUT.mkdir(parents=True, exist_ok=True)
    for name, h, w, cin, cout, ks, act, extreme in CASES:
        shift, sat, mig_words = write_case(name, h, w, cin, cout, ks, act, extreme, rng)
        assert mig_words <= 65536, f'{name} does not fit the MIG model'
        print(f'{name:12s} H={h:3d} W={w:3d} Cin={cin:4d} Cout={cout:4d} KS={ks} act={act} '
              f'shift={shift:2d} saturation={100 * sat:5.2f}% mig_words={mig_words}')
    (OUT / 'cases.txt').write_text(''.join(c[0] + '\n' for c in CASES))


if __name__ == '__main__':
    main()
