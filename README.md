# PicoTPU

Goal of the project is to develop hardware to run Convolution Neural Nets on a student FPGA. We chose to run a 416×416 quantized Tiny YOLOv2 inference on a Nexys A7-100T using an 8x8 INT8 systolic array. Been interested in CV and FPGAs recently.

Timing closed at 100 MHz with [FPGA bitstream](hardware/PicoTPU_Top.bit) here and reports below, including CNN end-to-end inference time. 

Project heavily inspired by Google TPU, but opted to scale down their 256x256 systolic array down to an 8x8 output-stationary design. Next steps include scaling systolic array to maximize utilization and minimize inference time (goal is to have YOLO on live camera feed).
 
## Resource utilization

Vivado 2024.1 reported these totals for the full routed board design, including DDR2 and peripherals. [Utilization report](reports/pico_100mhz_routed/utilization.rpt)

| Resource | Used | Available | Utilization |
|---|---:|---:|---:|
| LUTs | 13,054 | 63,400 | 20.59% |
| Flip-flops | 10,507 | 126,800 | 8.29% |
| Block RAM tiles | 49.5 | 135 | 36.67% |
| DSPs | 73 | 240 | 30.42% |
| Bonded I/O pins | 82 | 210 | 39.05% |

## Routed timing

| Check | Worst slack | Failing endpoints |
|---|---:|---:|
| Setup | +0.009 ns | 0 |
| Hold | +0.033 ns | 0 |

All internal endpoints were constrained. Three inputs and 19 outputs lacked external delay constraints. [Timing report](reports/pico_100mhz_routed/corrected.rpt)

## End-to-end network timing

The 416×416 RTL baseline completed all 15 network steps in **66,999,701 engine cycles**, or **670.0 ms** at 100 MHz, from network start to done. The test preloaded simulated DDR. Camera capture, USB transfer, and PC detection decoding are outside that interval. [Simulation log](reports/2026-12-02-full416-inference/run2.log)

For the current bitstream, added pooling and tile-write stages account for about **4.4 ms** of nominal overhead. That gives a **rough estimate of 674 ms per image** before changes in read latency, overlap, and DDR stalls. End-to-end latency on the board remains unmeasured.

## How to run the demo

You need the Nexys A7-100T with the OV7670 on the Pmod pins in [PicoTPU_Top.xdc](hardware/board/PicoTPU_Top.xdc), a USB cable to the board's UART, and Python with `software/requirements.txt` installed. The model files come from `software/quantize_int8.py`, written to `software/models/tiny-yolov2-int8/`.

1. **Bitstream.** Use the committed [hardware/PicoTPU_Top.bit](hardware/PicoTPU_Top.bit) (416×416), or rebuild it with `vivado -mode batch -source hardware/board/build_PicoTPU_Top.tcl`.
2. **Program** the board from Vivado Hardware Manager. The left seven-segment digit shows the `system_controller` state: 1 means calibration is done and the board waits for the model.
3. **Export the model image** once: `python software/golden/planar.py --size 416`. This writes `model_planar_416.bin` and prints `PASS export 416` when the layer table matches `hardware/rtl/planar_network_416.mem`.
4. **Upload:** `python software/host/demo.py --port PORT upload`. It sends the weights and biases to their DDR2 addresses, reads every block back, then sends START. The upload takes about 80 s at 3 Mbaud (about 40 s with `--fast`, which skips the read-back). `STATUS ... idle, press to capture` means the model is in.
5. **Run:** `python software/host/demo.py --port PORT run --check`. Press BTNC (`btn_center`) once to capture a frame and again to run the network. The PC waits for the results, reads the frame and the 13×13×425 output, and sends START to release the board.
6. **Success** looks like this: a list of detections and the saved files `demo_out/frame.png` and `demo_out/detections.png`. With `--check`, `MATCH` means the board's output equals `int_ref` on the same frame, byte for byte. Press BTNC again for the next frame and rerun `run`.

`python software/host/fpga_link.py --port PORT status` prints the STATUS flags at any time. `--loopback-sim` runs `demo.py` and `fpga_link.py` against a Python model of the board, with no hardware.
