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
- Network input (run_network): pixel-center nearest-neighbour resize of the BGR frame to
  256 x 256, src = ((2 * dst + 1) * src_size) // (2 * 256) on each axis, then BGR to RGB,
  then q = round(v * 64 / 255) (6 fractional bits, 0..64; v * 64 / 255 is never a tie).
- Camera input (frame_prep, what FramePrep.sv computes): 640 x 480 RGB565 frame, nearest
  neighbour with src = (dst * src_size) // 256, bit replication to 8 bits per channel
  (r8 = r5 << 3 | r5 >> 2, g8 = g6 << 2 | g6 >> 4, b8 = b5 << 3 | b5 >> 2), then
  q = (v + 2) >> 2, which equals round(v * 64 / 255) = (128 v + 255) // 510 for all v in 0..255.
- maxpool is 2x2. Stride 2 floors H and W. Stride 1 keeps H x W and pads the
  bottom and right with -128.

DDR data layout
- Memory is addressed in 8-byte words. Byte 0 of a word is bits [7:0].
- Feature map with H rows, W columns, C channels, XB = ceil(W / 8):
  word(y, xb, c) = base + (y * XB + xb) * C + c.
  Lane l (bits [8l+7:8l]) holds pixel x = 8 * xb + l. Lanes with x >= W are zero.
- Weights for filter group g (filters 8g..8g+7), K_WORDS = KS * KS * Cin:
  word = w_base + g * K_WORDS + k, with k = (c * KS + ky) * KS + kx (kernel column fastest,
  then kernel row, then channel; the order SpatialWindowGen.sv feeds the array).
  Lane f holds filter 8g + f. Filters past Cout are zero. The kernel is not flipped.
- Input buffer word k of a tile (any feeder) holds, in lane l, the input pixel at
  (y + ky - KS // 2, x0 + l + kx - KS // 2), channel c, for that same k; zero outside the image.
- Biases: 8 int32 per group in 4 words at b_base + 4g + i.
  Filter 8g + 2i is in bits [31:0], filter 8g + 2i + 1 in bits [63:32].
  Filters past Cout have bias 0.
- Camera frame (FRAME region): 640 x 480 RGB565, word = base + 160 * y + x // 4, pixel x % 4
  in bits [16i+15:16i]; pixel value = R[4:0] G[5:0] B[4:0] from bit 15 down.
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


def conv_sums(x, w):
    """Exact (unwrapped) sums. x [H,W,Cin] int8, w [Cout,Cin,KS,KS] int8 -> [H,W,Cout] int64.

    Multiplies in float64: every partial sum is below 9216 * 2^14 < 2^28, far inside the 2^53
    range where float64 integers are exact, so the result equals integer arithmetic.
    """
    h, wd, cin = x.shape
    cout, cin_w, ks, ks2 = w.shape
    if cin != cin_w or ks != ks2 or ks not in (1, 3):
        raise ValueError("shape mismatch or unsupported kernel")
    pad = ks // 2
    xp = np.zeros((h + 2 * pad, wd + 2 * pad, cin), dtype=np.float64)
    xp[pad:pad + h, pad:pad + wd] = x
    acc = np.zeros((h, wd, cout), dtype=np.float64)
    for ky in range(ks):
        for kx in range(ks):
            patch = xp[ky:ky + h, kx:kx + wd]                # [H,W,Cin]
            acc += patch @ w[:, :, ky, kx].astype(np.float64).T
    return acc.astype(np.int64)


def conv_accumulate(x, w):
    """Raw wrapped INT32 sums, as the MAC array. x [H,W,Cin] int8, w [Cout,Cin,KS,KS] -> [H,W,Cout] int64."""
    return wrap_int32(conv_sums(x, w))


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
    """w [Cout,Cin,KS,KS] int8 -> [groups*K_WORDS] uint64, word g*K_WORDS + (c*KS+ky)*KS + kx."""
    cout, cin, ks, _ = w.shape
    groups = -(-cout // 8)
    padded = np.zeros((groups * 8, cin, ks, ks), dtype=np.int8)
    padded[:cout] = w
    lanes = padded.reshape(groups, 8, cin, ks, ks).transpose(0, 2, 3, 4, 1)  # [G,Cin,ky,kx,8]
    return lanes_to_words(lanes.reshape(-1, 8))


def pack_bias(b):
    """b [Cout] int32 -> [groups*4] uint64, filter 2i in bits [31:0] of word i."""
    b = np.asarray(b, dtype=np.int64)
    groups = -(-len(b) // 8)
    padded = np.zeros(groups * 8, dtype=np.int32)
    padded[:len(b)] = b
    return np.ascontiguousarray(padded).view(np.uint64).copy()


def unpack_weights(words, cout, cin, ks):
    """Inverse of pack_weights: [groups*K_WORDS] uint64 -> w [Cout,Cin,KS,KS] int8."""
    groups = -(-cout // 8)
    lanes = words_to_lanes(words).reshape(groups, cin, ks, ks, 8)
    return lanes.transpose(0, 4, 1, 2, 3).reshape(groups * 8, cin, ks, ks)[:cout]


def unpack_bias(words, cout):
    """Inverse of pack_bias: [groups*4] uint64 -> b [Cout] int32."""
    return np.ascontiguousarray(np.asarray(words, dtype=np.uint64)).view(np.int32)[:cout].copy()


def preprocess(image_bgr, size=256):
    """BGR uint8 [h,w,3] -> int8 [size,size,3] RGB with 6 fractional bits (0..64).

    Pixel-center nearest-neighbour resize, src = ((2*dst + 1) * src_size) // (2*size).
    """
    h, w = image_bgr.shape[:2]
    ys = ((2 * np.arange(size) + 1) * h) // (2 * size)
    xs = ((2 * np.arange(size) + 1) * w) // (2 * size)
    rgb = image_bgr[ys][:, xs, ::-1].astype(np.int64)
    return ((128 * rgb + 255) // 510).astype(np.int8)


def bgr_to_rgb565(image_bgr, width=640, height=480):
    """BGR uint8 image -> uint16 [height, width] RGB565 frame, as the camera would deliver it:
    area resize to width x height, then each channel truncated to 5/6/5 bits."""
    import cv2
    im = cv2.resize(image_bgr, (width, height), interpolation=cv2.INTER_AREA).astype(np.uint16)
    b, g, r = im[..., 0], im[..., 1], im[..., 2]
    return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)


def pack_frame(frame):
    """uint16 [H, W] RGB565 frame (W multiple of 4) -> uint64 words, 4 pixels per word."""
    return np.ascontiguousarray(frame.astype('<u2')).view('<u8').reshape(-1).astype(np.uint64)


def unpack_frame(words, h=480, w=640):
    """Inverse of pack_frame: uint64 words -> uint16 [h, w]."""
    return np.ascontiguousarray(np.asarray(words, dtype='<u8')).view('<u2').reshape(h, w).copy()


def frame_prep(frame, size=256):
    """uint16 [480, 640] RGB565 frame -> int8 [size, size, 3] RGB at 6 fractional bits (0..64).

    Bit-exact model of FramePrep.sv: nearest neighbour src = (dst * src_size) // size, RGB565
    expanded to 8 bits by bit replication, then q = (v + 2) >> 2 = round(v * 64 / 255).
    """
    h, w = frame.shape
    ys = (np.arange(size) * h) // size
    xs = (np.arange(size) * w) // size
    p = frame[ys][:, xs].astype(np.int64)
    r5, g6, b5 = p >> 11, (p >> 5) & 63, p & 31
    rgb = np.stack([(r5 << 3) | (r5 >> 2), (g6 << 2) | (g6 >> 4), (b5 << 3) | (b5 >> 2)], axis=-1)
    return ((rgb + 2) >> 2).astype(np.int8)


def network_input(image):
    """BGR uint8 [h, w, 3] image -> preprocess; uint16 [480, 640] RGB565 frame -> frame_prep."""
    if image.ndim == 2 and image.dtype == np.uint16:
        return frame_prep(image)
    return preprocess(image)


def run_layers(x, net):
    """Run network steps on int8 x [H,W,C]. net: list of dicts with 'type' 'conv' (w, b, shift,
    act) or 'pool' (stride). Returns (final int8 map, [map after each step])."""
    maps = []
    for step in net:
        if step['type'] == 'conv':
            x = conv_layer(x, step['w'], step['b'], step['shift'], step['act'])
        else:
            x = maxpool(x, step['stride'])
        maps.append(x)
    return x, maps


def load_quantized(folder, size=256):
    """Network steps from quantize_int8.py outputs in folder (manifest, format, weights, biases)."""
    import json
    from pathlib import Path
    folder = Path(folder)
    manifest = json.loads((folder / 'manifest.json').read_text())
    formats = json.loads((folder / f'format-{size}.json').read_text())
    weights = np.fromfile(folder / 'weights.int8.bin', dtype=np.int8)
    biases = np.fromfile(folder / f'biases-{size}.int64.bin', dtype='<i8')
    net = []
    for spec, fmt in zip(manifest['layers'], formats['layers']):
        w = weights[spec['offset_bytes']:spec['offset_bytes'] + spec['bytes']].reshape(spec['shape'])
        o = fmt['bias_offset_bytes'] // 8
        b64 = biases[o:o + fmt['bias_count']]
        if np.any(b64 != b64.astype(np.int32)):
            raise ValueError(f"layer {spec['layer']} bias outside int32")
        net.append({'type': 'conv', 'w': w, 'b': b64.astype(np.int32),
                    'shift': fmt['requantization_right_shift'],
                    'act': spec['activation'] == 'leaky'})
        if spec['pool']:
            net.append({'type': 'pool', 'stride': int(spec['pool']['stride'])})
    return net


def run_network(image_bgr, net=None, folder=None):
    """Full Tiny YOLOv2 at 256 x 256. Returns (int8 [8,8,425] logits, [input, map after each step]).

    image_bgr is a BGR uint8 image (preprocess) or a uint16 [480, 640] RGB565 camera frame
    (frame_prep, the hardware path); see network_input.

    net defaults to load_quantized(folder or software/models/tiny-yolov2-int8).
    """
    if net is None:
        from pathlib import Path
        folder = folder or Path(__file__).resolve().parents[1] / 'models/tiny-yolov2-int8'
        net = load_quantized(folder)
    x = network_input(image_bgr)
    out, maps = run_layers(x, net)
    return out, [x] + maps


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
        assert np.array_equal(unpack_weights(pack_weights(w), cout, cin, ks), w)
        lanes = words_to_lanes(pack_weights(w))
        k_words = cin * ks * ks
        for f, c, ky, kx in [(0, 0, 0, ks - 1), (cout - 1, cin - 1, ks - 1, 0), (cout // 2, cin // 2, ks // 2, 0)]:
            k = (c * ks + ky) * ks + kx
            assert lanes[(f // 8) * k_words + k][f % 8] == w[f, c, ky, kx], "weight k-order"
        assert np.array_equal(unpack_bias(pack_bias(b), cout), b)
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
    v = np.arange(256)
    assert np.array_equal((v + 2) >> 2, (128 * v + 255) // 510), "camera rounding"
    frame = rng.integers(0, 1 << 16, (480, 640)).astype(np.uint16)
    assert np.array_equal(unpack_frame(pack_frame(frame)), frame)
    assert int(pack_frame(frame)[161]) >> 16 & 0xFFFF == frame[1, 5]
    x = frame_prep(frame)
    p = int(frame[(37 * 480) // 256, (101 * 640) // 256])
    g8 = ((p >> 5) & 63) << 2 | ((p >> 5) & 63) >> 4
    assert x.shape == (256, 256, 3) and x[37, 101, 1] == (g8 + 2) >> 2
    x = rng.integers(-128, 128, (5, 7, 3), dtype=np.int8)
    assert maxpool(x, 2).shape == (2, 3, 3) and maxpool(x, 1).shape == (5, 7, 3)
    print("int_ref self-test PASS")


if __name__ == "__main__":
    self_test()
