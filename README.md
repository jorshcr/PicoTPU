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
