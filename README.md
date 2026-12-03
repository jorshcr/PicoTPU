# PicoTPU, Systolic Array based inference engine on FPGA

Project started because I have recently been exploring computer vision, and wanted to learn a lot more about AI architecture and wanted to challenge myself to learn about designing hardware around it.

Chose to focus on getting a running an INT8 Tiny YOLOv2 object detection model on a Nexys A7-100T first with an **8×8 output-stationary systolic array**. Timing closed at 100 MHz, with RTL matching software baseline outputs.

The initial **8×8** design has been simulated and tested to run with **~670 ms network latency** from start to model outputs. Looking to explore other array sizes to maximize resource utilization.

 Inspired by [Google TPU paper](https://users.cs.duke.edu/~lkw34/papers/tpu-isca2017.pdf#page=2) , but with a slight scale down of the Systolic Array.

## Inference Engine Overview

Design is centered around a single Systolic Array, which passes activations and weights between neighboring multiply–accumulate units on each cycle. In this output-stationary design, each unit keeps its running sum until the tile is complete. The 8×8 array handles up to eight output pixel positions across eight filters per tile, multiplying INT8 operands and accumulating in INT32.
![PicoTPU inference engine, with the systolic array highlighted inside the convolution engine](docs/inference-datapath.svg)

## Software Model Quantization

Tiny YOLOv2 is a single-stage object detector. Our 416×416 configuration runs nine convolution and six max-pooling stages on the FPGA, then sends the raw 13×13×425 predictions to the host for decoding and non-maximum suppression. Specific layer sizes were very important in deciding the data widths and optimizing for latency.

The software quality test used the same 100 validation images for FP32 and INT8. A detection counted as correct when the predicted class matched and box IoU was at least 0.50. The RTL run used a single validation image and compared every stage output byte-for-byte with the integer software reference. [Software evaluation](reports/2026-11-18-lowbit/report.md) · [8×8 RTL log](reports/2026-12-02-full416-inference/run2.log)

| Implementation | Images | Precision | Recall | F1 | RTL agreement |
| --- | ---: | ---: | ---: | ---: | --- |
| FP32 software | 100 | 37.7% | 31.8% | 34.5% | — |
| INT8 software quantization simulation | 100 | 35.1% | 30.2% | 32.5% | — |
| INT8 RTL simulation | 1 | — | — | — | 0 byte mismatches across all 15 stages vs. the integer software reference |

## Inference latency

These results time one 416×416 frame from network start to done in RTL simulation at 100 MHz with preloaded simulated DDR. The interval covers convolution and pooling. Board-level frame latency remains unmeasured. All three array sizes passed the integer reference at every stage. [Per-stage timings and simulation logs](reports/2026-12-02-array-scaling/README.md)

| Array | Engine cycles per frame | Latency per frame | Speedup vs. 8×8 |
| --- | ---: | ---: | ---: |
| **8×8** | 66,999,701 | **670.00 ms** | 1.00× |
| 8×16 | 37,486,852 | 374.87 ms | 1.79× |
| 8×24 | 29,455,527 | 294.56 ms | 2.27× |

The 8×24 array cut frame latency by **56%** versus 8×8. Conv7 and Conv8 accounted for roughly two-thirds of the additional time saved when moving from 8×16 to 8×24. Pooling times were essentially unchanged between those two widths.

![Per-layer simulated latency for the 8×8, 8×16, and 8×24 arrays](reports/2026-12-02-array-scaling/layer-latency.png)

## Resource utilization and timing

Vivado 2024.1 routed the three inference engines out of context for the XC7A100T at a 100 MHz engine clock. The last column shows the separately routed full 8×8 board design, including DDR2 and peripherals. [Array implementation results](reports/2026-12-02-array-latency.md) · [8×24 utilization](reports/2026-12-02-array-scaling/routed_util.rpt) · [8×24 timing](reports/2026-12-02-array-scaling/routed_timing.rpt) · [Board utilization](reports/pico_100mhz_routed/utilization.rpt) · [Board timing](reports/pico_100mhz_routed/corrected.rpt)

| Metric | 8×8 engine | 8×16 engine | 8×24 engine | 8×8 full board |
| --- | ---: | ---: | ---: | ---: |
| LUTs / 63,400 | 7,506 | 13,660 | 19,352 | 13,054 |
| BRAM tiles / 135 | 48 | 80 | 112 | 49.5 |
| DSPs / 240 | 73 | 137 | 201 | 73 |
| Worst setup slack | +0.174 ns | +0.190 ns | +0.051 ns | +0.009 ns |
| Worst hold slack | +0.075 ns | +0.095 ns | +0.013 ns | +0.033 ns |

The 8×24 engine used **84% of available DSPs** and **83% of BRAM tiles**. The full-board timing report covers all internal endpoints. Three inputs and 19 outputs lacked external delay constraints.

## How to Run Project

1. Connect the OV7670 camera to the Nexys A7-100T using the board pin constraints. Connect the board’s USB UART to the PC and program the [8×8 bitstream](hardware/8x8_array/PicoTPU_Top.bit). See the [pin constraints](hardware/board/PicoTPU_Top.xdc).
2. Install the dependencies in `software/requirements.txt`, prepare the INT8 weights with `python -m software.model_tools.quantize_int8`, then export and upload the FPGA model.
3. Press **BTNC** once to capture, then again to run inference. Read the saved frame and detections with the host utility.

```sh
python software/golden/planar.py --size 416
python software/demo.py --port PORT upload
python software/demo.py --port PORT run --check
```

The live viewer shows the camera frame and detections side by side and updates the same window for each capture. Press Q or Esc to quit. Use `--no-show` for one capture without a window.

Replace `PORT` with the board’s serial port. The last command saves `demo_out/frame.png` and `demo_out/detections.png` and compares the retrieved predictions with the integer software reference.

## Full report

<!-- Add the published report link here. -->
