"""Bit-exact integer reference for one Tiny YOLOv2 convolution layer on the FPGA.

This file is the source of truth for numeric results. The RTL must match it exactly.

Arithmetic
- Accumulate int8 * int8 products in a wrapping INT32 accumulator.
- Add the INT32 bias as a 33-bit sum (no wrap).
- requantize() mirrors PostProcessor.sv stages 2 to 5: magnitude of the biased sum,
  multiply by 104858 (negative and activation on) or 1 << 20, keep the 54-bit
  product, shift right by 20 + shift with one round half to even, restore the
  sign, saturate to int8. shift must be 0..15.
- Convolution is stride 1 with zero padding KS // 2, KS in {1, 3}.
- maxpool is 2x2. Stride 2 floors H and W. Stride 1 keeps H x W and pads the
  bottom and right with -128.

DDR data layout
- Memory is addressed in 8-byte words. Byte 0 of a word is bits [7:0].
- Feature map with H rows, W columns, C channels, XB = ceil(W / 8):
  word(y, xb, c) = base + (y * XB + xb) * C + c.
  Lane l (bits [8l+7:8l]) holds pixel x = 8 * xb + l. Lanes with x >= W are zero.
- Weights for filter group g (filters 8g..8g+7), K_WORDS = KS * KS * Cin:
  word = w_base + g * K_WORDS + k, with k = (ky * KS + kx) * Cin + c.
  Lane f holds filter 8g + f. Filters past Cout are zero.
- Biases: 8 int32 per group in 4 words at b_base + 4g + i.
  Filter 8g + 2i is in bits [31:0], filter 8g + 2i + 1 in bits [63:32].
  Filters past Cout have bias 0.
- One 128-bit MIG word n holds 8-byte word 2n in bits [63:0] and word 2n + 1 in
  bits [127:64].
"""
from fractions import Fraction
import numpy as np

LEAKY_Q20 = 104858
ONE_Q20 = 1 << 20


def wrap_int32(a):
    """Wrap int64 array a to signed 32 bits, as the MAC accumulator does."""
    a = np.asarray(a, dtype=np.int64)
    return ((a + (1 << 31)) & 0xFFFFFFFF) - (1 << 31)


def requantize(acc_plus_bias, shift, activation):
    """Biased sums (int64 array, 33-bit range) to int8, exactly as PostProcessor.sv.

    shift: layer right shift 0..15. activation: Leaky ReLU on negatives if true.
    """
    if not 0 <= shift <= 15:
        raise ValueError(f"shift {shift} outside 0..15")
    v = np.asarray(acc_plus_bias, dtype=np.int64)
    if v.size and (v.min() < -(1 << 32) or v.max() >= (1 << 32)):
        raise ValueError("biased sum outside 33-bit range")
    negative = v < 0
    magnitude = np.abs(v)
    coeff = np.where(negative & bool(activation), LEAKY_Q20, ONE_Q20).astype(np.int64)
    product = magnitude * coeff                      # at most 2^52, fits int64
    total = 20 + shift
    whole = product >> total
    guard = (product >> (total - 1)) & 1
    sticky = (product & ((1 << (total - 1)) - 1)) != 0
    rounded = whole + (guard & (sticky | (whole & 1)))
    out = np.where(negative, -np.minimum(rounded, 128), np.minimum(rounded, 127))
    return out.astype(np.int8)


def conv_accumulate(x, w):
    """Raw wrapped INT32 sums. x [H,W,Cin] int8, w [Cout,Cin,KS,KS] int8 -> [H,W,Cout] int64."""
    h, wd, cin = x.shape
    cout, cin_w, ks, ks2 = w.shape
    if cin != cin_w or ks != ks2 or ks not in (1, 3):
        raise ValueError("shape mismatch or unsupported kernel")
    pad = ks // 2
    xp = np.zeros((h + 2 * pad, wd + 2 * pad, cin), dtype=np.int64)
    xp[pad:pad + h, pad:pad + wd] = x
    acc = np.zeros((h, wd, cout), dtype=np.int64)
    for ky in range(ks):
        for kx in range(ks):
            patch = xp[ky:ky + h, kx:kx + wd]                # [H,W,Cin]
            acc += patch @ w[:, :, ky, kx].astype(np.int64).T
    return wrap_int32(acc)


def conv_layer(x, w, b, shift, act):
    """One layer. x [H,W,Cin] int8, w [Cout,Cin,KS,KS] int8, b [Cout] int32 -> [H,W,Cout] int8."""
    acc = conv_accumulate(x, w)
    return requantize(acc + np.asarray(b, dtype=np.int64), shift, act)


def maxpool(x, stride):
    """2x2 max pool of x [H,W,C] int8. Stride 2 floors H, W; stride 1 pads bottom/right with -128."""
    h, wd, c = x.shape
    if stride == 2:
        x = x[:h // 2 * 2, :wd // 2 * 2]
        return x.reshape(h // 2, 2, wd // 2, 2, c).max(axis=(1, 3))
    if stride == 1:
        xp = np.full((h + 1, wd + 1, c), -128, dtype=np.int8)
        xp[:h, :wd] = x
        return np.maximum.reduce([xp[:h, :wd], xp[1:, :wd], xp[:h, 1:], xp[1:, 1:]])
    raise ValueError("stride must be 1 or 2")


def lanes_to_words(lanes):
    """[N,8] int8 lanes -> [N] uint64 words, lane 0 in bits [7:0]."""
    return np.ascontiguousarray(np.asarray(lanes, dtype=np.int8)).view(np.uint64).reshape(-1)


def words_to_lanes(words):
    """[N] uint64 words -> [N,8] int8 lanes."""
    return np.ascontiguousarray(np.asarray(words, dtype=np.uint64)).view(np.int8).reshape(-1, 8)


def pack_fmap(x):
    """x [H,W,C] int8 -> [H*XB*C] uint64 words in (y, xb, c) order, zero lanes past W."""
    h, wd, c = x.shape
    xb = -(-wd // 8)
    padded = np.zeros((h, xb * 8, c), dtype=np.int8)
    padded[:, :wd] = x
    lanes = padded.reshape(h, xb, 8, c).transpose(0, 1, 3, 2)   # [H,XB,C,8]
    return lanes_to_words(lanes.reshape(-1, 8))


def unpack_fmap(words, h, wd, c):
    """[H*XB*C] uint64 words -> x [H,W,C] int8."""
    xb = -(-wd // 8)
    lanes = words_to_lanes(words).reshape(h, xb, c, 8).transpose(0, 1, 3, 2)
    return lanes.reshape(h, xb * 8, c)[:, :wd]


def pack_weights(w):
    """w [Cout,Cin,KS,KS] int8 -> [groups*K_WORDS] uint64, word g*K_WORDS + (ky*KS+kx)*Cin + c."""
    cout, cin, ks, _ = w.shape
    groups = -(-cout // 8)
    padded = np.zeros((groups * 8, cin, ks, ks), dtype=np.int8)
    padded[:cout] = w
    lanes = padded.reshape(groups, 8, cin, ks, ks).transpose(0, 3, 4, 2, 1)  # [G,ky,kx,Cin,8]
    return lanes_to_words(lanes.reshape(-1, 8))


def pack_bias(b):
    """b [Cout] int32 -> [groups*4] uint64, filter 2i in bits [31:0] of word i."""
    b = np.asarray(b, dtype=np.int64)
    groups = -(-len(b) // 8)
    padded = np.zeros(groups * 8, dtype=np.int32)
    padded[:len(b)] = b
    return np.ascontiguousarray(padded).view(np.uint64).copy()


def words8_to_mig128(words, base):
    """8-byte words starting at word address base -> {mig_index: 128-bit int}.

    Halves not covered by words are left out of the merge, so the caller fills them.
    """
    out = {}
    for i, word in enumerate(np.asarray(words, dtype=np.uint64)):
        addr = base + i
        n, half = addr >> 1, addr & 1
        out[n] = out.get(n, 0) | (int(word) << (64 * half))
    return out


def _naive_conv(x, w, b, shift, act):
    """Plain-loop reference for the self-test."""
    h, wd, cin = x.shape
    cout, _, ks, _ = w.shape
    pad = ks // 2
    acc = np.zeros((h, wd, cout), dtype=np.int64)
    for y in range(h):
        for xx in range(wd):
            for f in range(cout):
                s = 0
                for ky in range(ks):
                    for kx in range(ks):
                        iy, ix = y + ky - pad, xx + kx - pad
                        if 0 <= iy < h and 0 <= ix < wd:
                            s += int(np.dot(x[iy, ix].astype(np.int64), w[f, :, ky, kx].astype(np.int64)))
                s = ((s + (1 << 31)) & 0xFFFFFFFF) - (1 << 31)
                acc[y, xx, f] = s + int(b[f])
    return requantize(acc, shift, act)


def _exact_round(v, shift):
    """Round half to even of v / 2^shift with Fraction, saturated to int8."""
    q = Fraction(int(v), 1 << shift)
    fl = q.numerator // q.denominator
    rem = q - fl
    r = fl + (1 if rem > Fraction(1, 2) or (rem == Fraction(1, 2) and fl % 2) else 0)
    return max(-128, min(127, r))


def self_test():
    """Check conv_layer against loops, requantize against Fraction, and pack/unpack round trips."""
    rng = np.random.default_rng(1)
    for h, wd, cin, cout, ks, act in [(5, 11, 3, 10, 3, 1), (4, 9, 7, 9, 1, 0), (1, 1, 2, 3, 3, 1)]:
        x = rng.integers(-128, 128, (h, wd, cin), dtype=np.int8)
        w = rng.integers(-128, 128, (cout, cin, ks, ks), dtype=np.int8)
        b = rng.integers(-2**20, 2**20, cout).astype(np.int32)
        assert np.array_equal(conv_layer(x, w, b, 9, act), _naive_conv(x, w, b, 9, act))
        assert np.array_equal(unpack_fmap(pack_fmap(x), h, wd, cin), x)
    vals = list(range(-1100, 1100)) + list(rng.integers(-2**32, 2**32, 3000)) + [-2**32, 2**32 - 1]
    for shift in range(16):
        got = requantize(np.array(vals, dtype=np.int64), shift, False)
        want = [_exact_round(v, shift) for v in vals]
        assert list(got) == want, f"requantize mismatch at shift {shift}"
    try:
        requantize(np.array([0]), 16, False)
        raise AssertionError("shift 16 accepted")
    except ValueError:
        pass
    x = rng.integers(-128, 128, (5, 7, 3), dtype=np.int8)
    assert maxpool(x, 2).shape == (2, 3, 3) and maxpool(x, 1).shape == (5, 7, 3)
    print("int_ref self-test PASS")


if __name__ == "__main__":
    self_test()
