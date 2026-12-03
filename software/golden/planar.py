"""DDR layout of the PicoTPU_Top board design (hardware/rtl, planar engine) and its model image.

int_ref.py computes the numbers; this file places them in DDR the way PicoTPU_Top reads and
writes them. Addresses are byte addresses (the UART bridge uses 8-byte words: word = byte // 8).

Memory map (from hardware/rtl/planar_network_<size>.mem, CameraFrameWriter.sv, SystemCore.sv)
  FRAME     0x0000000  raw camera crop, size x size RGB565, 4 pixels per 8-byte word,
                       pixel i of a word in bits [16i+15:16i] (int_ref.pack_frame)
  MAP_A     0x1000000  network input (written by CameraFrameWriter), then even-step outputs
  BIASES    0x1400000  little-endian int32 values grouped by array width, layers in order
  MAP_B     0x1800000 (416) / 0x1200000 (256)  odd-step outputs; the final output is here
  WEIGHTS   0x2000000  per conv layer, per filter group: packed INT8 vectors
                       ((c, ky, kx) order, one vector across the array columns), padded to 16 bytes
Feature maps are planar: byte(c, y, x) = base + (c * H + y) * P + x, P = W rounded up to 16.
Bytes x >= W of a row are padding and are not part of the result.
Network input: camera_prep(frame) = int_ref.frame_prep(frame, size) on the size x size crop
(no resize), the same arithmetic as CameraFrameWriter's (v8 + 2) >> 2.

Layer table rows (160 bits, NetworkController): pool [144], H [143:135], W [134:126],
Cin [125:115], Cout [114:104], 3x3 [103], shift [102:99], leaky [98], pool stride [97:96],
then input, output, weight and bias bases in 8-byte words at [95:72], [71:48], [47:24],
[23:0]. Pool rows have zero weight and bias bases.

Model image file (model_planar_<size>.bin): b'PTPUMDL1', u32 size, u32 segment count, then
per segment u32 byte address and u32 length, then the segment bytes in order (all
little-endian). Segments: weights, biases. The PC uploads each segment to its address.

  python planar.py [--size 416|256] [--out FILE]   export and check against the RTL table
  python planar.py --self-test                    pack/unpack round trips, both sizes
"""
import argparse
import os
import struct
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import int_ref                                      # noqa: E402

SOFTWARE = Path(__file__).resolve().parents[1]
HARDWARE = SOFTWARE.parent / 'hardware'
VARIANT = os.environ.get('PICOTPU_ARRAY', '8x8')
ARRAY_WIDTHS = {'8x8': 8, '8x16': 16, '8x24': 24}
if VARIANT not in ARRAY_WIDTHS:
    raise ValueError(f'Unsupported PICOTPU_ARRAY: {VARIANT!r}')
FILTERS = ARRAY_WIDTHS[VARIANT]


def model_path(size):
    if VARIANT == '8x8':
        return MODEL_DIR / f'model_planar_{size}.bin'
    return MODEL_DIR / f'model_{VARIANT}_{size}.bin'
MODEL_DIR = SOFTWARE / 'models/tiny-yolov2-int8'
MAGIC = b'PTPUMDL1'
FRAME_BASE, MAP_A, BIAS_BASE, WEIGHT_BASE = 0x0, 0x1000000, 0x1400000, 0x2000000
MAP_B = {416: 0x1800000, 256: 0x1200000}
SIZES = (416, 256)


def table_file(size):
    """The board's layer table for this input size."""
    return HARDWARE / f'{VARIANT}_array/rtl/planar_network_{size}.mem'


def pitch(width):
    """Bytes per feature-map row: width rounded up to 16."""
    return -(-width // 16) * 16


def pack_planar(x):
    """int8 [H, W, C] -> planar bytes, rows padded with zeros to 16 bytes."""
    h, w, c = x.shape
    planes = np.zeros((c, h, pitch(w)), dtype=np.int8)
    planes[:, :, :w] = np.asarray(x, dtype=np.int8).transpose(2, 0, 1)
    return planes.tobytes()


def unpack_planar(data, h, w, c):
    """Planar bytes (at least c * h * pitch(w)) -> int8 [H, W, C]."""
    planes = np.frombuffer(bytes(data), dtype=np.int8, count=c * h * pitch(w))
    return planes.reshape(c, h, pitch(w))[:, :, :w].transpose(1, 2, 0).copy()


def planar_bytes(h, w, c):
    """Size of a planar map in bytes."""
    return c * h * pitch(w)


def camera_prep(frame):
    """uint16 [N, N] RGB565 crop -> int8 [N, N, 3], what CameraFrameWriter writes to MAP_A."""
    n = frame.shape[0]
    assert frame.shape == (n, n), frame.shape
    return int_ref.frame_prep(frame, n)


def weight_group_bytes(cin, ks):
    """Bytes per filter group, rounded to a MIG beat."""
    return pitch(cin * ks * ks * FILTERS)


def pack_filter_group_data(weights, bias):
    cout, cin, ky, kx = weights.shape
    pad = (-cout) % FILTERS
    padded = np.pad(weights, ((0, pad), (0, 0), (0, 0), (0, 0)))
    vectors = padded.reshape(-1, FILTERS, cin, ky, kx).transpose(0, 2, 3, 4, 1)
    groups = vectors.reshape(-1, cin * ky * kx * FILTERS)
    packed = np.pad(groups, ((0, 0), (0, -groups.shape[1] % 16)))
    return packed.astype(np.int8).tobytes(), np.pad(bias, (0, pad)).astype('<i4').tobytes()


def table_row(step):
    """160-bit layer table row from a dict (see the module docstring)."""
    s = step
    return (s['pool'] << 144 | s['h'] << 135 | s['w'] << 126 | s['cin'] << 115 |
            s['cout'] << 104 | (s['ks'] == 3) << 103 | s['shift'] << 99 | s['act'] << 98 |
            s['stride'] << 96 | (s['in'] // 8) << 72 | (s['out'] // 8) << 48 |
            (s['wt'] // 8) << 24 | s['bi'] // 8)


def parse_row(value):
    """Inverse of table_row."""
    f = lambda lsb, n: (value >> lsb) & ((1 << n) - 1)   # noqa: E731
    return {'pool': f(144, 1), 'h': f(135, 9), 'w': f(126, 9), 'cin': f(115, 11),
            'cout': f(104, 11), 'ks': 3 if f(103, 1) else 1, 'shift': f(99, 4),
            'act': f(98, 1), 'stride': f(96, 2), 'in': 8 * f(72, 24), 'out': 8 * f(48, 24),
            'wt': 8 * f(24, 24), 'bi': 8 * f(0, 24)}


def read_table(path):
    """Layer table .mem file -> list of row dicts."""
    rows = [ln.strip() for ln in Path(path).read_text().splitlines()]
    return [parse_row(int(r, 16)) for r in rows if r and not r.startswith('//')]


def build(net, size):
    """int_ref network steps -> (layer table row dicts, weight bytes, bias bytes, output dict)."""
    h = w = size
    c = 3
    a, b = MAP_A, MAP_B[size]
    wt, bi = WEIGHT_BASE, BIAS_BASE
    weights, biases, rows = bytearray(), bytearray(), []
    for s in net:
        row = {'pool': 0, 'h': h, 'w': w, 'cin': c, 'cout': c, 'ks': 1, 'shift': 0, 'act': 0,
               'stride': 0, 'in': a, 'out': b, 'wt': 0, 'bi': 0}
        if s['type'] == 'pool':
            row.update(pool=1, stride=s['stride'])
            if s['stride'] == 2:
                h, w = h // 2, w // 2
        else:
            cout, cin, ks, _ = s['w'].shape
            assert cin == c and 0 <= s['shift'] <= 15
            row.update(cout=cout, ks=ks, shift=s['shift'], act=int(s['act']), wt=wt, bi=bi)
            packed, bias = pack_filter_group_data(s['w'], s['b'])
            weights += packed
            biases += bias
            wt += len(packed)
            bi += len(bias)
            c = cout
        rows.append(row)
        a, b = b, a
    output = {'base': a, 'H': h, 'W': w, 'C': c, 'bytes': planar_bytes(h, w, c)}
    return rows, bytes(weights), bytes(biases), output


def output_region(rows):
    """Final output {base, H, W, C, bytes} from layer table rows."""
    last = rows[-1]
    h, w = last['h'], last['w']
    if last['pool'] and last['stride'] == 2:
        h, w = h // 2, w // 2
    return {'base': last['out'], 'H': h, 'W': w, 'C': last['cout'],
            'bytes': planar_bytes(h, w, last['cout'])}


def write_model(path, size, segments):
    """Model image file: header then segments [(byte address, bytes)]."""
    head = MAGIC + struct.pack('<II', size, len(segments))
    head += b''.join(struct.pack('<II', addr, len(data)) for addr, data in segments)
    Path(path).write_bytes(head + b''.join(data for _, data in segments))


def read_model(path):
    """Model image file -> (size, [(byte address, bytes)])."""
    raw = Path(path).read_bytes()
    if raw[:8] != MAGIC:
        raise ValueError(f'{path}: not a PicoTPU model image (expected {MAGIC!r})')
    size, n = struct.unpack_from('<II', raw, 8)
    spans = [struct.unpack_from('<II', raw, 16 + 8 * i) for i in range(n)]
    pos, segments = 16 + 8 * n, []
    for addr, length in spans:
        segments.append((addr, raw[pos:pos + length]))
        pos += length
    return size, segments


def net_from_ddr(read, rows):
    """Rebuild int_ref network steps from DDR, as the board reads them. read(byte address, n)
    returns n bytes; rows are layer table row dicts."""
    net = []
    for r in rows:
        if r['pool']:
            net.append({'type': 'pool', 'stride': r['stride']})
            continue
        groups = -(-r['cout'] // FILTERS)
        size = groups * weight_group_bytes(r['cin'], r['ks'])
        vectors = np.frombuffer(read(r['wt'], size), np.int8).reshape(groups, -1)
        vectors = vectors[:, :FILTERS * r['cin'] * r['ks']**2].reshape(
            groups, r['cin'], r['ks'], r['ks'], FILTERS)
        weights = vectors.transpose(0, 4, 1, 2, 3).reshape(-1, r['cin'], r['ks'], r['ks'])
        net.append({'type': 'conv', 'w': weights[:r['cout']],
                    'b': np.frombuffer(read(r['bi'], 4 * FILTERS * groups), '<i4')[:r['cout']],
                    'shift': r['shift'], 'act': bool(r['act'])})
    return net


def export(size, out=None, net=None):
    """Write the model image and check its layer table against the RTL's. Returns (path,
    rows, mismatches) where mismatches lists (step, field, ours, rtl)."""
    net = net or int_ref.load_quantized(MODEL_DIR, size)
    rows, weights, biases, _ = build(net, size)
    out = Path(out or model_path(size))
    write_model(out, size, [(WEIGHT_BASE, weights), (BIAS_BASE, biases)])
    rtl = read_table(table_file(size))
    bad = [(i, 'rows', len(rows), len(rtl))] if len(rows) != len(rtl) else []
    for i, (ours, theirs) in enumerate(zip(rows, rtl)):
        bad += [(i, k, ours[k], theirs[k]) for k in ours if ours[k] != theirs[k]]
    return out, rows, bad


def self_test():
    """Round trips and table checks with a random network of the real shapes."""
    rng = np.random.default_rng(3)
    x = rng.integers(-128, 128, (13, 13, 5), dtype=np.int8)
    assert np.array_equal(unpack_planar(pack_planar(x), 13, 13, 5), x)
    assert len(pack_planar(x)) == 5 * 13 * 16
    frame = rng.integers(0, 1 << 16, (32, 32), dtype=np.uint16)
    assert np.array_equal(int_ref.unpack_frame(int_ref.pack_frame(frame), 32, 32), frame)
    for size in SIZES:
        rows = read_table(table_file(size))
        assert all(parse_row(table_row(r)) == r for r in rows)
        net = []
        for r in rows:
            if r['pool']:
                net.append({'type': 'pool', 'stride': r['stride']})
            else:
                net.append({'type': 'conv', 'shift': r['shift'], 'act': bool(r['act']),
                            'w': rng.integers(-128, 128, (r['cout'], r['cin'], r['ks'], r['ks']), dtype=np.int8),
                            'b': rng.integers(-1 << 20, 1 << 20, r['cout']).astype(np.int32)})
        ours, weights, biases, output = build(net, size)
        assert ours == rows, f'{size}: layer table differs'
        assert output == output_region(rows)
        mem = {WEIGHT_BASE: weights, BIAS_BASE: biases}

        def read(addr, n):
            base = WEIGHT_BASE if addr >= WEIGHT_BASE else BIAS_BASE
            return mem[base][addr - base:addr - base + n]
        back = net_from_ddr(read, rows)
        for s, t in zip(net, back):
            if s['type'] == 'conv':
                assert np.array_equal(s['w'], t['w']) and np.array_equal(s['b'], t['b'])
    print('planar self-test PASS: planar maps, frames, layer tables and model image for 416 and 256')


def main():
    """Command line front end."""
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    p.add_argument('--size', type=int, choices=SIZES, default=416)
    p.add_argument('--out', help='model image path (default path depends on PICOTPU_ARRAY)')
    p.add_argument('--self-test', action='store_true')
    args = p.parse_args()
    if args.self_test:
        self_test()
        return
    out, rows, bad = export(args.size, args.out)
    size, segments = read_model(out)
    for addr, data in segments:
        print(f'  segment {addr:#09x}: {len(data)} bytes')
    if bad:
        for step, field, ours, rtl in bad:
            print(f'  step {step} {field}: export {ours}, {table_file(args.size).name} {rtl}')
        sys.exit(f'FAIL: layer table differs from {table_file(args.size).name}')
    print(f'PASS export {args.size}: {out.name} ({out.stat().st_size} bytes), all {len(rows)} '
          f'rows match {table_file(args.size).name}')


if __name__ == '__main__':
    main()
