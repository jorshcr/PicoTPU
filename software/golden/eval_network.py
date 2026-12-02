"""Evaluate int_ref.run_network (bit-exact integer Tiny YOLOv2, 256 x 256) on the fixed
100-image COCO val2017 set, and check the exported DDR model reproduces it exactly.

1. Self-consistency: the network rebuilt from model_256.bin + layers_256.json must give
   outputs identical to the quantize_int8.py files, at every step, on every image.
2. Accuracy: decode with quantize_int8.py's region decoder, NMS and scoring; report
   precision, recall and F1 next to the FP32 baseline and the INT8 simulation.
   Also runs the integer network on OpenCV's bilinear input blob, to separate the
   resize choice from integer arithmetic, and on the camera hardware path: each image is
   converted to a 640 x 480 RGB565 frame (int_ref.bgr_to_rgb565) and prepared by
   int_ref.frame_prep (what FramePrep.sv computes).
3. Divergence: per stage (conv + its pool), relative RMS error of the integer output
   (bilinear input, dequantized) against the FP32 network, averaged over images.
Writes outputs/int-network-256/results.json.
"""
import json
import sys
from pathlib import Path

import cv2
import numpy as np

SOFTWARE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SOFTWARE))
import int_ref                                      # noqa: E402
import export_ddr                                   # noqa: E402
from quantize_int8 import (build_stages, decoder, detect, evaluate,  # noqa: E402
                           read_folded)

MODEL = SOFTWARE / 'models/tiny-yolov2-int8'
IMAGES = SOFTWARE / 'models/coco-val2017-fixed100/images'
OUT = SOFTWARE / 'outputs/int-network-256'


def bilinear_input(image):
    """OpenCV blob input (as the INT8 simulation): [256,256,3] int8 at 6 fractional bits."""
    blob = cv2.dnn.blobFromImage(image, 1 / 255, (256, 256), swapRB=True)[0].transpose(1, 2, 0)
    return np.clip(np.rint(blob.astype(np.float64) * 64), -128, 127).astype(np.int8)


def stage_maps(maps, net):
    """Integer maps at FP32 stage boundaries (after each conv, or after its pool)."""
    out = []
    for i, step in enumerate(net):
        nxt = net[i + 1]['type'] if i + 1 < len(net) else 'conv'
        if step['type'] == 'pool' or nxt == 'conv':
            out.append(maps[i])
    return out


def summarize(rows):
    """Precision, recall, F1 and counts from per-image evaluate() rows."""
    tp, fp, fn = [sum(r[k] for r in rows) for k in ('tp', 'fp', 'fn')]
    return {'detections': sum(r['detections'] for r in rows), 'tp': tp, 'fp': fp, 'fn': fn,
            'precision': tp / (tp + fp) if tp + fp else 0.0, 'recall': tp / (tp + fn),
            'f1': 2 * tp / (2 * tp + fp + fn)}


def main():
    """Run the checks and print the accuracy table."""
    cv2.setNumThreads(4)
    layout = json.loads((Path(__file__).parent / 'layers_256.json').read_text())
    net = int_ref.load_quantized(MODEL)
    net_ddr = export_ddr.net_from_ddr(MODEL / 'model_256.bin', layout)
    frac = [json.loads((MODEL / 'format-256.json').read_text())['layers'][i]['output_fractional_bits']
            for i in range(9)]
    fp32 = build_stages(read_folded(), 256)
    decode = decoder(256)
    baseline = json.loads((SOFTWARE / 'outputs/benchmark-val2017-100/results.json').read_text())
    sim = json.loads((SOFTWARE / 'outputs/int8-validation/results.json').read_text())
    sim256 = next(r for r in sim['results'] if r['size'] == 256)['int8_simulated']

    rows = {'nearest': [], 'bilinear': [], 'camera': []}
    err_num, err_den = np.zeros(9), np.zeros(9)
    for n, rec in enumerate(baseline['images']):
        image = cv2.imread(str(IMAGES / rec['image']))
        out, maps = int_ref.run_network(image, net)
        out_ddr, maps_ddr = int_ref.run_network(image, net_ddr)
        if not all(np.array_equal(a, b) for a, b in zip(maps, maps_ddr)):
            raise AssertionError(f'{rec["image"]}: DDR model differs from quantizer model')
        variants = {'nearest': out, 'bilinear': int_ref.run_layers(bilinear_input(image), net),
                    'camera': int_ref.run_network(int_ref.bgr_to_rgb565(image), net)}
        for name, result in variants.items():
            logits = result if name == 'nearest' else result[0]
            blob = (logits.astype(np.float32) * 2.0 ** -frac[-1]).transpose(2, 0, 1)[None]
            decode.setInput(np.ascontiguousarray(blob))
            preds = detect(decode.forward(), image)
            rows[name].append(evaluate(preds, rec['ground_truth'], rec.get('crowd_regions', [])))
        # FP32 network stage by stage against the integer stages (bilinear input)
        a = cv2.dnn.blobFromImage(image, 1 / 255, (256, 256), swapRB=True)
        ints = stage_maps(variants['bilinear'][1], net)
        for i, stage in enumerate(fp32):
            stage.setInput(a)
            a = stage.forward()
            got = ints[i].astype(np.float64).transpose(2, 0, 1)[None] * 2.0 ** -frac[i]
            err_num[i] += float(np.mean((got - a) ** 2))
            err_den[i] += float(np.mean(a.astype(np.float64) ** 2))
        if (n + 1) % 25 == 0:
            print(f'evaluated {n + 1}/100', flush=True)

    table = {'FP32 (OpenCV, bilinear)': baseline['summary']['256'],
             'INT8 simulation (quantize_int8.py)': sim256,
             'Integer int_ref, nearest resize': summarize(rows['nearest']),
             'Integer int_ref, bilinear input': summarize(rows['bilinear']),
             'Integer int_ref, camera path (RGB565)': summarize(rows['camera'])}
    rel = np.sqrt(err_num / err_den)
    print('PASS self-consistency: model_256.bin reproduces every step on all 100 images')
    print(f'{"":36s} {"dets":>5s} {"TP":>4s} {"FP":>4s} {"FN":>4s} {"P %":>6s} {"R %":>6s} {"F1 %":>6s}')
    for name, s in table.items():
        print(f'{name:36s} {s["detections"]:5d} {s["tp"]:4d} {s["fp"]:4d} {s["fn"]:4d} '
              f'{100 * s["precision"]:6.2f} {100 * s["recall"]:6.2f} {100 * s["f1"]:6.2f}')
    print('relative RMS error vs FP32 per stage (bilinear input): ' +
          ' '.join(f'{i}:{100 * r:.1f}%' for i, r in enumerate(rel)))
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / 'results.json').write_text(json.dumps(
        {'table': table, 'stage_relative_rms_error': rel.tolist(),
         'images': {k: [{key: r[key] for key in ('detections', 'tp', 'fp', 'fn')} for r in v]
                    for k, v in rows.items()}}, indent=1))


if __name__ == '__main__':
    main()
