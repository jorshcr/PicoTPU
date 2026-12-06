# PicoTPU

PicoTPU is a SystemVerilog accelerator that runs **INT8 Tiny YOLOv2 object detection** on a Nexys A7-100T FPGA. It captures a camera frame, runs the neural network on the FPGA, and sends the predictions to a PC to draw bounding boxes.

I built it to explore how CNN's map onto hardware. Inspired by Google's TPU, I started with an 8×8 output-stationary systolic array. [Google TPU paper](https://users.cs.duke.edu/~lkw34/papers/tpu-isca2017.pdf#page=2)

|  |  |
| --- | --- |
| Largest array to meet 100 MHz timing | **8×24** · 192 MACs |
| RTL simulation | **294.6 ms/frame** at 100 MHz, 8×24 |
| Routed 8×24 engine | **201/240 DSPs** (84%) and **112/135 BRAM tiles** (83%) |
| Routed 8×24 board timing | **100 MHz met**, +0.037 ns setup, +0.024 ns hold slack |
| RTL verification | **Bit-exact** vs. the INT8 reference across all 15 stages for one 8×8 test frame |
| On-board demo | **8×24** camera-to-PC object detection. [Run the demo](#how-to-run-project) |

## Vision Model Overview
![Hardware capture of sheep on a screen, showing the camera frame on the left and Tiny YOLOv2 detections on the right](docs/hardware-captures/hardwaretest01.png)
[More hardware captures](docs/hardware-captures/)

I began the design process with choosing the CNN to run that fit within my board's memory constraints. I chose Tiny YOLOv2, a single-stage object detector, for its small model size and practical use cases. My 416×416 configuration uses nine convolution and six max-pooling stages, then sends a 13×13×425 prediction tensor to the host for decoding and non-maximum suppression.

To increase compatiability with hardware, I **quantized the model to INT8** with minimal loss of detection quality. I evaluated FP32 and simulated INT8 quantization on the same 100 validation images. A detection counted as correct when the predicted class matched and box IoU was at least 0.50. [Software evaluation](reports/2026-11-18-lowbit/report.md)

| Software model | Images | Precision | Recall | F1 |
| --- | ---: | ---: | ---: | ---: |
| Tiny YOLOv2 FP32 | 100 | 37.7% | 31.8% | 34.5% |
| Tiny YOLOv2 INT8 quantization simulation | 100 | 35.1% | 30.2% | 32.5% |

In a separate test on one validation image, the 8×8 RTL matched the integer software reference byte for byte across all 15 stages (7,210,385 output bytes). [8×8 RTL log](reports/2026-12-02-full416-inference/run2.log)

## Hardware System Overview
I heavily focused on the Inference Engine, opting for a simpler top-level system to minimize the extra development time of a demo.

On initialization of the board, a host device will upload the model weights into DDR2 memory via UART (same USB needed for bitstream uploading). Once uploaded, a button press will capture a single camera frame to both memory and host device, another button press will feed the image into the inference engine and send a start signal. Upon completion, the model outputs are streamed to the host device to decode and draw bounding boxes on the image.
![PicoTPU system diagram showing the camera, Nexys A7, DDR2, 8×24 inference engine, and host PC](docs/picotpu_system_diagram.svg)
## Inference engine
My design is centered around a systolic array, where I began this project with a simple 8x8 array and later scaling to 8x24, and possibly larger in the future to maximize resource utilization.

I chose **output-stationary** over weight-stationary to increase simplicity as the sum stored in each MAC after the dot product completes is a single spatial pixel with max 8 output channels. For the 8x8 array each tile output 8 spatial positions with 8 channels each, which allowed the design to write those outputs away easily without needing to reaccess until using them as inputs for the next layer.
![Inference engine block diagram showing network control, convolution, pooling, and the shared memory port](docs/picotpu_inference_engine_block_diagram_v2.svg)
Side note: I also found **DDR2 request overhead** can stall the array while it waits for input rows, so I implemented batch read rather than single row reads with handshakes in between. In a separate RTL timing experiment, batching reads cut simulated input wait from about 1,094 ms to 90 ms. [DDR2 batching experiment](reports/ddr-batch/latency.md)

## Results in context

- **Array efficiency.** The nine convolutions total **2.703 GMACs per frame**, summing `H × W × Cin × Cout × K²` from the 416×416 layer table. At 192 MACs and 100 MHz, the 8×24 peaks at **19.2 GMAC/s**, giving an ideal convolution time of **140.8 ms**. The **294.6 ms** simulated frame delivers **9.18 GMAC/s**, or **48% of peak**, with pooling, data movement, and control included in elapsed cycles. [RTL layer table](hardware/8x24_array/rtl/planar_network_416.mem)

- **Laptop CPU baseline.** FP32 Tiny YOLOv2 took **36.4 ms/frame median** on an AMD Ryzen 7 8845HS using OpenCV DNN 4.13.0 with eight threads. I timed 50 single-image forward passes after five warmups, using a preprocessed 416×416 image. The timing excludes image preparation and host post-processing.

## Array scaling and resources

I timed one 416×416 frame from network start to done in RTL simulation at 100 MHz with preloaded simulated DDR. The interval covers convolution and pooling. The routed 8×8 board design used **13,054 LUTs, 10,507 flip-flops, 49.5 BRAM tiles, and 73 DSPs**. [8×8 full-board utilization report](reports/pico_100mhz_routed/utilization.rpt) · [Per-stage timing logs](reports/2026-12-02-array-scaling/README.md)

| Array | Engine cycles per frame | Latency per frame | Speedup vs. 8×8 | Scaling efficiency |
| --- | ---: | ---: | ---: | ---: |
| **8×8** | 66,999,701 | **670.00 ms** | 1.00× | 100% |
| 8×16 | 37,486,852 | 374.87 ms | 1.79× | 89% |
| 8×24 | 29,455,527 | 294.56 ms | 2.27× | 76% |

Vivado 2024.1 routed the three inference engines out of context for the XC7A100T at a 100 MHz engine clock. The last column gives the full 8×8 board design, including DDR2 and peripherals. [8×8 reports](hardware/8x8_array/RESULTS.md) · [8×16 reports](hardware/8x16_array/RESULTS.md) · [8×24 reports](hardware/8x24_array/RESULTS.md)

| Metric | 8×8 engine | 8×16 engine | 8×24 engine | 8×8 full board |
| --- | ---: | ---: | ---: | ---: |
| LUTs / 63,400 | 7,506 | 13,660 | 19,352 | 13,054 |
| FFs / 126,800 | 5,183 | 9,918 | 14,013 | 10,507 |
| BRAM tiles / 135 | 48 | 80 | 112 | 49.5 |
| DSPs / 240 | 73 | 137 | 201 | 73 |
| Worst setup slack | +0.174 ns | +0.190 ns | +0.051 ns | +0.009 ns |
| Worst hold slack | +0.075 ns | +0.095 ns | +0.013 ns | +0.033 ns |

Scaling efficiency is speedup divided by the increase in MAC count. The full-board 8×8 timing report covers all internal endpoints. Three inputs and 19 outputs lacked external delay constraints.

The 8×24 array cut frame latency by **56%** versus 8×8. Conv7 and Conv8 accounted for roughly two-thirds of the additional time saved when moving from 8×16 to 8×24. Pooling times were essentially unchanged between those two widths.
![Per-layer simulated latency for the 8×8, 8×16, and 8×24 arrays](reports/2026-12-02-array-scaling/layer-latency.png)
## Further Scaling
With DSP usage approaching 100%, another way of scaling Systolic Array size is by utilizing LUTs to implement MACs. LUT resources are heavily underutilized compared to DSPs and a preliminary experiment was ran to implement 120 more MACs using LUTs.

The 13×24 experiment reached **204.07 ms/frame** in RTL simulation at 100 MHz, a **31% latency reduction** from 8×24. The routed engine used **37,161 LUTs, 21,906 FFs, 112 BRAM tiles, and 199 DSPs**. Setup timing remains unresolved at **−0.127 ns**. [13×24 experiment](reports/13x24/README.md)

This could be a future avenue for this project to explore the maximum systollic array size that could fit on the hardware. However, continually increasing the array in this way yields decreasing efficiency and will likely lead to running out of BRAM before MAC limits.
Furthermore, this scaling is likely not the best solution in reducing the frame latency. Further efforts in this project requires a more in depth analysis of MAC utilization and optimizing memory access.

## How to Run The Project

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
