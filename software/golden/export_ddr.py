"""Export Tiny YOLOv2 (256 x 256, INT8) as a DDR image and a per-step layer table.

Inputs: models/tiny-yolov2-int8/ from quantize_int8.py (weights, 256 biases and formats).
Outputs:
- models/tiny-yolov2-int8/model_256.bin: raw DDR bytes from MODEL_BASE (the bias region) to the
  end of the weights region; byte offset = (word_address - MODEL_BASE) * 8. Not committed.
- software/golden/layers_256.json: memory map, one row per network step, and output format.
- hardware/rtl/layer_table_256.mem: the same rows for $readmemh, one 160-bit hex word per step.

Memory map (8-byte word addresses; every region starts on a 4096-word boundary, so on a
128-bit MIG word):
  FRAME    saved camera frame, 640 x 480 RGB565 (76800 words, int_ref.pack_frame layout)
  FMAP_A   ping-pong feature map A, sized for the largest feature map; holds the input image
  FMAP_B   ping-pong feature map B, same size
  OUTPUT   final 8 x 8 x 425 int8 logits (int_ref feature-map layout)
  BIAS     biases of all 9 conv layers, 4 words per filter group (int_ref.pack_bias)
  WEIGHTS  weights of all 9 conv layers (int_ref.pack_weights, k = (c * KS + ky) * KS + kx)
Feature maps use the int_ref layout: word(y, xb, c) = base + (y * XB + xb) * C + c.
Step i reads the buffer step i-1 wrote; the input image is in FMAP_A; the last conv writes OUTPUT.

layer_table_256.mem row, bit positions in the 160-bit word (bits 159:145 are zero):
  [144]      type        0 = conv, 1 = maxpool
  [143:135]  H           input height
  [134:126]  W           input width
  [125:115]  Cin         input channels
  [114:104]  Cout        output channels (= Cin for maxpool)
  [103]      k3          1 = 3x3 kernel, 0 = 1x1 (0 for maxpool)
  [102:99]   shift       requantization right shift (0 for maxpool)
  [98]       act         1 = Leaky ReLU (0 for maxpool)
  [97:96]    pool_stride 2 or 1 for maxpool, 0 for conv
  [95:72]    in_base     input feature map word address
  [71:48]    out_base    output feature map word address
  [47:24]    w_base      weight word address (0 for maxpool)
  [23:0]     b_base      bias word address (0 for maxpool)
"""
import json
from pathlib import Path

import numpy as np
import int_ref

SOFTWARE = Path(__file__).resolve().parents[1]
ROOT = SOFTWARE.parent
MODEL = SOFTWARE / 'models/tiny-yolov2-int8'
SIZE = 256
ALIGN = 4096
FIELDS = [('type', 1), ('H', 9), ('W', 9), ('Cin', 11), ('Cout', 11), ('k3', 1), ('shift', 4),
          ('act', 1), ('pool_stride', 2), ('in_base', 24), ('out_base', 24), ('w_base', 24),
          ('b_base', 24)]


def fmap_words(h, w, c):
    """Words in an int_ref feature map of H x W x C."""
    return h * (-(-w // 8)) * c


def align(addr):
    """Round a word address up to the region alignment."""
    return -(-addr // ALIGN) * ALIGN


def plan_steps(net, size=SIZE):
    """Shapes per step: list of (step dict, H, W, Cin, Cout) at the step's input."""
    h = w = size
    c = 3
    rows = []
    for step in net:
        if step['type'] == 'conv':
            cout = step['w'].shape[0]
            rows.append((step, h, w, c, cout))
            c = cout
        else:
            rows.append((step, h, w, c, c))
            if step['stride'] == 2:
                h, w = h // 2, w // 2
    return rows


def out_shape(step, h, w):
    """Output H, W of a step whose input is H x W."""
    if step['type'] == 'pool' and step['stride'] == 2:
        return h // 2, w // 2
    return h, w


def memory_map(net, size=SIZE):
    """Region bases and sizes in words, plus each conv's weight and bias word count."""
    rows = plan_steps(net, size)
    largest = fmap_words(size, size, 3)
    for step, h, w, cin, cout in rows:
        oh, ow = out_shape(step, h, w)
        largest = max(largest, fmap_words(oh, ow, cout))
    convs = [s for s in net if s['type'] == 'conv']
    w_words = [-(-s['w'].shape[0] // 8) * s['w'][0].size for s in convs]
    b_words = [-(-s['w'].shape[0] // 8) * 4 for s in convs]
    last = rows[-1]
    sizes = [('FRAME', 640 * 480 * 2 // 8), ('FMAP_A', largest), ('FMAP_B', largest),
             ('OUTPUT', fmap_words(*out_shape(last[0], last[1], last[2]), last[4])),
             ('BIAS', sum(b_words)), ('WEIGHTS', sum(w_words))]
    regions, cursor = {}, 0
    for name, words in sizes:
        regions[name] = {'base': cursor, 'words': words}
        cursor = align(cursor + words)
    return regions, w_words, b_words


def build(net, final_frac, size=SIZE):
    """Layer table rows and the model DDR words (from BIAS base to the end of WEIGHTS)."""
    regions, w_words, b_words = memory_map(net, size)
    model_base = regions['BIAS']['base']
    end = regions['WEIGHTS']['base'] + regions['WEIGHTS']['words']
    words = np.zeros(end - model_base, dtype=np.uint64)
    w_at, b_at = regions['WEIGHTS']['base'], regions['BIAS']['base']
    buf = ['FMAP_A', 'FMAP_B']
    table, conv_i = [], 0
    rows = plan_steps(net, size)
    for i, (step, h, w, cin, cout) in enumerate(rows):
        src = regions[buf[i % 2]]['base']
        dst = regions['OUTPUT']['base'] if i == len(rows) - 1 else regions[buf[(i + 1) % 2]]['base']
        row = {'step': i, 'type': 0, 'H': h, 'W': w, 'Cin': cin, 'Cout': cout, 'k3': 0, 'shift': 0,
               'act': 0, 'pool_stride': 0, 'in_base': src, 'out_base': dst, 'w_base': 0, 'b_base': 0}
        if step['type'] == 'conv':
            pw, pb = int_ref.pack_weights(step['w']), int_ref.pack_bias(step['b'])
            words[w_at - model_base:w_at - model_base + len(pw)] = pw
            words[b_at - model_base:b_at - model_base + len(pb)] = pb
            row.update(k3=int(step['w'].shape[2] == 3), shift=step['shift'], act=int(step['act']),
                       w_base=w_at, b_base=b_at)
            w_at += w_words[conv_i]
            b_at += b_words[conv_i]
            conv_i += 1
        else:
            row.update(type=1, pool_stride=step['stride'])
        table.append(row)
    oh, ow = out_shape(rows[-1][0], rows[-1][1], rows[-1][2])
    layout = {'size': size, 'word_bytes': 8, 'region_alignment_words': ALIGN, 'regions': regions,
              'model_bin': {'file': 'model_256.bin', 'base_word': model_base, 'words': len(words)},
              'output': {'H': oh, 'W': ow, 'C': rows[-1][4], 'fractional_bits': final_frac,
                         'base': regions['OUTPUT']['base']},
              'input': {'H': size, 'W': size, 'C': 3, 'fractional_bits': 6,
                        'base': regions['FMAP_A']['base']},
              'mem_fields_msb_first': FIELDS, 'steps': table}
    return layout, words


def mem_line(row):
    """One layer table row as 40 hex digits (160 bits, fields packed MSB first per FIELDS)."""
    value = 0
    for name, width in FIELDS:
        assert 0 <= row[name] < (1 << width), (name, row[name])
        value = (value << width) | row[name]
    return f'{value:040x}'


def net_from_ddr(bin_path, layout):
    """Network steps rebuilt from model_256.bin bytes and the layer table (for self-checks)."""
    return net_from_words(np.fromfile(bin_path, dtype='<u8'), layout)


def net_from_words(words, layout):
    """Network steps rebuilt from the model's uint64 DDR words (model_bin base onward) and the
    layer table."""
    base = layout['model_bin']['base_word']
    net = []
    for row in layout['steps']:
        if row['type'] == 1:
            net.append({'type': 'pool', 'stride': row['pool_stride']})
            continue
        ks = 3 if row['k3'] else 1
        groups = -(-row['Cout'] // 8)
        k = ks * ks * row['Cin']
        w = int_ref.unpack_weights(words[row['w_base'] - base:row['w_base'] - base + groups * k],
                                   row['Cout'], row['Cin'], ks)
        b = int_ref.unpack_bias(words[row['b_base'] - base:row['b_base'] - base + groups * 4], row['Cout'])
        net.append({'type': 'conv', 'w': w, 'b': b, 'shift': row['shift'], 'act': bool(row['act'])})
    return net


def main():
    """Write model_256.bin, layers_256.json and layer_table_256.mem; print the memory map."""
    net = int_ref.load_quantized(MODEL, SIZE)
    formats = json.loads((MODEL / f'format-{SIZE}.json').read_text())
    layout, words = build(net, formats['layers'][-1]['output_fractional_bits'])
    words.astype('<u8').tofile(MODEL / 'model_256.bin')
    (Path(__file__).parent / 'layers_256.json').write_text(json.dumps(layout, indent=1))
    header = ['// Tiny YOLOv2 256 x 256 layer table, one row per step; see software/golden/export_ddr.py',
              '// fields MSB first: ' + ' '.join(f'{n}[{w}]' for n, w in FIELDS) + ' (bits 159:145 zero)']
    (ROOT / 'hardware/rtl/layer_table_256.mem').write_text(
        '\n'.join(header + [mem_line(r) for r in layout['steps']]) + '\n')
    print(f'{"region":8s} {"base (word)":>12s} {"base (byte)":>12s} {"words":>9s} {"MiB":>6s}')
    for name, r in layout['regions'].items():
        print(f'{name:8s} {r["base"]:#12x} {r["base"] * 8:#12x} {r["words"]:9d} {r["words"] * 8 / 2**20:6.2f}')
    print(f'model_256.bin: {len(words) * 8} bytes from word {layout["model_bin"]["base_word"]:#x}')
    for r in layout['steps']:
        kind = 'conv' if r['type'] == 0 else f'pool/{r["pool_stride"]}'
        print(f'step {r["step"]:2d} {kind:7s} {r["H"]:3d}x{r["W"]:<3d} {r["Cin"]:4d}->{r["Cout"]:<4d} '
              f'k3={r["k3"]} shift={r["shift"]} act={r["act"]} in={r["in_base"]:#x} out={r["out_base"]:#x} '
              f'w={r["w_base"]:#x} b={r["b_base"]:#x}')


if __name__ == '__main__':
    main()
