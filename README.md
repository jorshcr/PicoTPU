# PicoTPU

PicoTPU is a SystemVerilog accelerator that runs **INT8 Tiny YOLOv2 object detection on a Nexys A7-100T FPGA**. It captures a camera frame, runs the neural network on the FPGA, and sends the predictions to a PC to draw bounding boxes.

I built it to explore how computer vision models map onto hardware. Inspired by Google's TPU, I started with an **8×8 output-stationary systolic array**. [Google TPU paper](https://users.cs.duke.edu/~lkw34/papers/tpu-isca2017.pdf#page=2)

## Inference Engine Overview

The core part of the design is a Systolic Array, that allows Multiply Accumulate Units (MAC Units) to pass along values and save greatly on memory access needs. This specific systolic array design is **output stationary** due to the TinyYOLO model we are running requires frequent weight loading with high channel outputs as the network progresses.

![Systolic array showing data passing between processing elements, with memory at the edges](docs/systolic-array-dataflow.png)

In the 8×8 array, INT8 activations move right and INT8 weights move down. Each MAC computes one INT32 sum for one output position and filter. Each complete tiles result in max 8 spatial pixels with 8 output channels (or 64 values).
![Inference engine block diagram showing network control, convolution, pooling, and the shared memory port](docs/inference-datapath.svg)
The higher-level Inference engine has a network controller that reads the layer table and runs either convolution or max pooling to complete the network. Both use the same DDR2 interface.

## Software Model Quantization

Tiny YOLOv2 is a single-stage object detector. My 416×416 configuration uses nine convolution and six max-pooling stages, then sends a 13×13×425 prediction tensor to the host for decoding and non-maximum suppression.
![Hardware capture of sheep on a screen, showing the camera frame on the left and Tiny YOLOv2 detections on the right](docs/hardware-captures/hardwaretest01.png)

[More hardware captures](docs/hardware-captures/)

I evaluated FP32 and simulated INT8 quantization on the same 100 validation images. A detection counted as correct when the predicted class matched and box IoU was at least 0.50. [Software evaluation](reports/2026-11-18-lowbit/report.md)

| Software model | Images | Precision | Recall | F1 |
| --- | ---: | ---: | ---: | ---: |
| Tiny YOLOv2 FP32 | 100 | 37.7% | 31.8% | 34.5% |
| Tiny YOLOv2 INT8 quantization simulation | 100 | 35.1% | 30.2% | 32.5% |

In a separate test on one validation image, the 8×8 RTL matched the integer software reference byte for byte across all 15 stages (7,210,385 output bytes). [8×8 RTL log](reports/2026-12-02-full416-inference/run2.log)

## Inference latency

I timed one 416×416 frame from network start to done in RTL simulation at 100 MHz with preloaded simulated DDR. The interval covers convolution and pooling. Board-level latency remains unmeasured. The routed 8×8 board design used **13,054 LUTs, 10,507 flip-flops, 49.5 BRAM tiles, and 73 DSPs**. [8×8 full-board utilization report](reports/pico_100mhz_routed/utilization.rpt) · [Per-stage timing logs](reports/2026-12-02-array-scaling/README.md)

| Array | Engine cycles per frame | Latency per frame | Speedup vs. 8×8 |
| --- | ---: | ---: | ---: |
| **8×8** | 66,999,701 | **670.00 ms** | 1.00× |
| 8×16 | 37,486,852 | 374.87 ms | 1.79× |
| 8×24 | 29,455,527 | 294.56 ms | 2.27× |

Vivado 2024.1 routed the three inference engines out of context for the XC7A100T at a 100 MHz engine clock. The last column gives the full 8×8 board design, including DDR2 and peripherals. [8×8 reports](hardware/8x8_array/RESULTS.md) · [8×16 reports](hardware/8x16_array/RESULTS.md) · [8×24 reports](hardware/8x24_array/RESULTS.md)

| Metric | 8×8 engine | 8×16 engine | 8×24 engine | 8×8 full board |
| --- | ---: | ---: | ---: | ---: |
| LUTs / 63,400 | 7,506 | 13,660 | 19,352 | 13,054 |
| FFs / 126,800 | 5,183 | 9,918 | 14,013 | 10,507 |
| BRAM tiles / 135 | 48 | 80 | 112 | 49.5 |
| DSPs / 240 | 73 | 137 | 201 | 73 |
| Worst setup slack | +0.174 ns | +0.190 ns | +0.051 ns | +0.009 ns |
| Worst hold slack | +0.075 ns | +0.095 ns | +0.013 ns | +0.033 ns |

The 8×24 engine used **84% of available DSPs** and **83% of BRAM tiles**. The full-board timing report covers all internal endpoints. Three inputs and 19 outputs lacked external delay constraints.

The 8×24 array cut frame latency by **56%** versus 8×8. Conv7 and Conv8 accounted for roughly two-thirds of the additional time saved when moving from 8×16 to 8×24. Pooling times were essentially unchanged between those two widths.

![Per-layer simulated latency for the 8×8, 8×16, and 8×24 arrays](reports/2026-12-02-array-scaling/layer-latency.png)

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
