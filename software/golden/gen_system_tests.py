"""Generate SystemCore_tb fixtures: a reduced Tiny YOLOv2 with the real 15-step structure at
the real 256 x 256 input (so FramePrep's output is its input), with few channels and random
int8 weights, laid out by export_ddr.py's memory-map rules, and int_ref's output for the
camera model's frame.

The camera model in SystemCore_tb sends the same frame every time: pixel (y, x) is
{(y ^ (x >> 2)) & 255, (x + 3y) & 255} as {first byte, second byte}; see camera_frame().

Writes hardware/testbench/data/system/:
- layer_table.mem: export_ddr.py row format, one 160-bit row per step.
- model.hex: the model words (BIAS base to the end of WEIGHTS), 16 hex digits per line, which
  the testbench uploads over the UART like demo.py upload.
- output.hex: int_ref's OUTPUT region words for the camera frame.
- params.hex: 32-bit values: model base word, model words, output base, output words,
  input map base, the weight word the mutation corrupts (index into model.hex), its XOR mask
  (low 32 bits).
"""
from pathlib import Path
import numpy as np
import int_ref
import export_ddr
from gen_net_tests import build_net

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'hardware/testbench/data/system'
SIZE = 256
# (Cout, KS, leaky, pool stride after it) per conv: the real network's steps, fewer channels
CONVS = [(8, 3, 1, 2), (8, 3, 1, 2), (16, 3, 1, 2), (16, 3, 1, 2), (16, 3, 1, 2),
         (16, 3, 1, 1), (32, 3, 1, 0), (16, 3, 1, 0), (16, 1, 0, 0)]
CORRUPT_MASK = 0x40                 # flips bit 6 of one int8 weight


def camera_frame():
    """The SystemCore_tb camera model's frame: uint16 [480, 640] RGB565."""
    y, x = np.mgrid[0:480, 0:640]
    return (((y ^ (x >> 2)) & 255) << 8 | ((x + 3 * y) & 255)).astype(np.uint16)


def output_words(x, net):
    """Packed OUTPUT region words of net on input map x."""
    return int_ref.pack_fmap(int_ref.run_layers(x, net)[0])


def main():
    """Build the network on the camera frame's input map and write the fixtures."""
    rng = np.random.default_rng(2029)
    x = int_ref.frame_prep(camera_frame())
    net, _ = build_net(rng, x, CONVS)
    assert len(net) == 15
    layout, model = export_ddr.build(net, 0, SIZE)
    steps, out = layout['steps'], output_words(x, net)
    assert steps[0]['in_base'] == layout['input']['base']

    # Mutation target: the first weight word of conv 0, checked to change the output
    corrupt = steps[0]['w_base'] - layout['model_bin']['base_word']
    bad = model.copy()
    bad[corrupt] ^= np.uint64(CORRUPT_MASK)
    path = OUT / 'bad_model.bin'
    OUT.mkdir(parents=True, exist_ok=True)
    bad.astype('<u8').tofile(path)
    bad_net = export_ddr.net_from_ddr(path, layout)
    path.unlink()
    bad_out = output_words(x, bad_net)
    assert np.count_nonzero(bad_out != out), 'the corrupted weight does not change the output'

    header = ['// Reduced Tiny YOLOv2 256 x 256 layer table; see software/golden/gen_system_tests.py',
              '// fields MSB first: ' + ' '.join(f'{n}[{w}]' for n, w in export_ddr.FIELDS)]
    (OUT / 'layer_table.mem').write_text(
        '\n'.join(header + [export_ddr.mem_line(r) for r in steps]) + '\n')
    (OUT / 'model.hex').write_text(''.join(f'{int(v):016x}\n' for v in model))
    (OUT / 'output.hex').write_text(''.join(f'{int(v):016x}\n' for v in out))
    params = [layout['model_bin']['base_word'], len(model), layout['output']['base'], len(out),
              layout['input']['base'], corrupt, CORRUPT_MASK]
    (OUT / 'params.hex').write_text(''.join(f'{v:08x}\n' for v in params))
    end = layout['regions']['WEIGHTS']['base'] + layout['regions']['WEIGHTS']['words']
    print(f'model: {len(model)} words from {params[0]:#x}; output {len(out)} words at {params[2]:#x}; '
          f'input map at {params[4]:#x}; DDR end word {end:#x} ({(end + 1) // 2} MIG words)')
    print(f'mutation: model word {corrupt} ^ {CORRUPT_MASK:#x} changes '
          f'{np.count_nonzero(bad_out != out)} of {len(out)} output words')


if __name__ == '__main__':
    main()
