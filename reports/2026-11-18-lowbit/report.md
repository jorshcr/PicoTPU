# Tiny YOLOv2: W4A4 versus W4A8

W4A4 stores each weight and intermediate activation with 4 bits. W4A8 keeps weights at 4 bits but gives activations 8 bits. Both use the entire original network, including the first and last layers.

## Results on the same 100 validation images

| Format | Input | Detections | Correct | Precision | Recall | F1 | Mean confidence |
|---|---:|---:|---:|---:|---:|---:|---:|
| FP32 | 416 | 740 | 225 | 37.7% | 31.8% | 34.5% | 46.3% |
| W8A8 | 416 | 760 | 214 | 35.1% | 30.2% | 32.5% | 45.6% |
| W4A4 | 416 | 3426 | 2 | 0.1% | 0.3% | 0.1% | 49.5% |
| W4A8 | 416 | 31 | 0 | 0.0% | 0.0% | 0.0% | 33.1% |
| FP32 | 256 | 563 | 171 | 36.2% | 24.2% | 29.0% | 47.7% |
| W8A8 | 256 | 574 | 172 | 35.8% | 24.3% | 29.0% | 47.2% |
| W4A4 | 256 | 1787 | 3 | 0.2% | 0.4% | 0.2% | 49.5% |
| W4A8 | 256 | 24 | 0 | 0.0% | 0.0% | 0.0% | 33.5% |

There are 708 individually labeled objects. “Correct” counts predictions with the right class and at least 50% box intersection-over-union. Precision tells you how many scored predictions were correct; recall tells you how many labeled objects were found. Higher confidence alone does not mean higher accuracy. Crowd regions are handled separately.

## What happened

Both direct 4-bit conversions failed in this test. W4A4 produced thousands of boxes but only 2 correct detections at 416 and 3 at 256. W4A8 produced very few boxes and no correct detections. Those few W4A4 matches do not make it a useful detector.

A major warning sign is the weight rounding: depending on the layer, 67.8% to 99.7% of weights became zero. One shared scale per layer must accommodate large weights, leaving many smaller weights too small to represent. Keeping 8-bit activations cannot restore information already lost from the weights. This supports trying a different weight-quantization method before reducing activation precision further.

Of the versions tested so far, INT8 preserves detection quality far better. Four-bit weights save another 5.61 MB, but this particular conversion loses nearly all useful detections. This does not establish that W4A4 or W4A8 cannot work with better scaling or retraining.

## What you gain

Both variants share 5.61 MB of packed weights: half the INT8 weight storage and roughly one eighth of the original FP32 file. Each resolution/variant adds a small INT32 bias file and scale metadata. W4A4 activation buffers can be half the size of W4A8 if packed. These savings do not imply a measured FPGA speedup.

## How to interpret this experiment

This is direct post-training quantization, with no retraining. It uses the same per-layer power-of-two scaling approach as the previous INT8 experiment, including 10% activation headroom. Four bits permit only 16 integer values, so fine differences can disappear, especially in intermediate features. First and final layers are also quantized: no hidden higher-precision exceptions.

Scales come only from the same 64 training images; the separate fixed val2017 set was not used for tuning. This result applies to this quantization recipe and these 100 images, not every possible 4-bit model. Per-channel scales or quantization-aware training could give different results but were not tested here.

These are precision simulations: exported weights are genuinely packed 4-bit integers, but convolution and leaky ReLU run in FP32 between quantization steps. Sigmoid, softmax, box decoding and NMS remain floating point. There is no bit-exact RTL or native low-bit speed claim. Precision/recall/F1 are fixed-threshold metrics, not COCO mAP.

## Files

- `weights.w4.packed.bin`: shared packed weights, two signed two's-complement values per byte, first value in the low nibble.
- `manifest.json`: shapes, OIHW ordering, byte offsets, scales, calibration/validation IDs, bias format and safe accumulator widths.
- `biases-W4A4-416.int32.bin` and the other three bias files: little-endian signed INT32 biases.
- `results.json`: all predictions, per-image counts and layer clipping/zero counts.

Integer arithmetic specification: real = integer × 2^(-fractional_bits). Accumulate products plus bias at input_fractional_bits + weight_fractional_bits; apply leaky ReLU with rational slope 1/10 to negative values; rescale to the output binary point with nearest/ties-even rounding and saturation. Combine division and shifting before rounding. Max pooling preserves the binary point; stride-one pooling pads the bottom/right with negative infinity. Host decoding uses dequantized final logits. The simulator approximates these steps, rather than serving as a bit-exact reference.
