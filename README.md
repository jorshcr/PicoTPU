# PicoTPU
A SystemVerilog accelerator for **INT8 Tiny YOLOv2 object detection** on a Nexys A7-100T FPGA, from camera capture to bounding boxes drawn by a PC.

![Hardware capture of sheep on a screen, showing the camera frame on the left and Tiny YOLOv2 detections on the right](docs/hardware-captures/hardwaretest01.png)
[More hardware captures](docs/hardware-captures/)

I built it to explore how CNNs map onto resource-constrained hardware. I chose object detection after building a classical vision project on the same FPGA and writing RTL for its OV7670 camera. Inspired by Google's TPU, I started with an 8×8 output-stationary systolic array. [Google TPU paper](https://users.cs.duke.edu/~lkw34/papers/tpu-isca2017.pdf#page=2)

I scaled the systolic array to 8×24, met **100 MHz** timing, and cut simulated inference to **294.6 ms/frame**, a **2.27× speedup** over 8×8. DSP and BRAM usage already exceed 80%, limiting room for further scaling.

| | |
| --- | --- |
| On-board demo | **8×24** camera-to-PC object detection ([run it](#how-to-run-the-project)) |
| Largest array to meet 100 MHz timing | **8×24** · 192 MACs |
| RTL simulation | **294.6 ms/frame** at 100 MHz (8×24) |
| Routed 8×24 engine | **201/240 DSPs** (84%), **112/135 BRAM tiles** (83%) |
| Routed 8×24 board timing | **100 MHz met**, +0.037 ns setup, +0.024 ns hold slack |
| Effective throughput | **48% of peak** across the simulated frame |
| RTL verification | **Bit-exact** across 15 stages on one 416×416 frame per build (8×8, 8×16, and 8×24) |

## System overview
I focused heavily on the inference engine and kept the top-level system simple to reduce development complexity.

On initialization, a host PC uploads the model weights into DDR2 over UART (the same USB cable used for programming the bitstream). A button press then captures one camera frame to DDR2. A second press starts the inference engine. When it finishes, the host reads the saved frame and output tensor, decodes the predictions, and draws the bounding boxes.

![PicoTPU system diagram showing the camera, Nexys A7, DDR2, 8×24 inference engine, and host PC](docs/picotpu_system_diagram.svg)

**Camera capture.** At startup, SCCB programs the OV7670 for 640×480 RGB565 at a 24 MHz pixel clock. The FPGA crops the upper-left 416×416 pixels, saves the RGB565 frame, and expands each color to eight bits before rounding it into three planar INT8 buffers in DDR2. [SCCB register table](hardware/8x24_array/rtl/ov7670_rgb565_vga.mem) · [Frame writer](hardware/8x24_array/rtl/CameraFrameWriter.sv)

**Memory.** Xilinx 7-series MIG provides the native DDR2 interface. The engine alternates between feature maps A and B across layers. [Address definitions and packing](software/golden/planar.py)

![Inclusive DDR2 byte ranges for the 416×416 camera frame, alternating feature maps, packed biases, and weights. Feature map ranges show maximum occupancy.](docs/picotpu_ddr2_memory_layout.svg)

**Clocking.** The camera runs at 24 MHz, the engine at 100 MHz, and the MIG user interface at 81.25 MHz. An asynchronous FIFO carries pixels from the camera to the MIG domain. Two-flop synchronizers carry request and completion toggles, with transfer descriptors held stable through the handshake. [Capture CDC](hardware/8x24_array/rtl/Ov7670Capture.sv) · [Engine CDC](hardware/8x24_array/rtl/inference_top.sv)

**Host link.** USB UART runs at 3 Mbaud, 8N1. Requests carry a sync byte, command, word address, count, optional payload, and an 8-bit additive checksum. The packed weights and biases total 11,486,864 bytes, with an estimated 82 s upload including read-back verification. The host reads 88,400 bytes of padded predictions and unpacks 71,825 INT8 logits. [UART protocol](software/host/fpga_link.py)

## Inference engine
The core is a systolic array: MAC units pass values to their neighbors, which greatly reduces memory accesses. INT8 activations move right, INT8 weights move down, and each MAC accumulates one INT32 sum for one output position and filter. An 8×24 tile produces up to eight spatial positions × 24 output channels (192 values).

I chose **output-stationary** to keep each output's partial sum in one MAC until the dot product finishes. The engine then writes the completed tile to DDR2 for the next layer.

![Inference engine block diagram showing network control, convolution, pooling, and the shared memory port](docs/picotpu_inference_engine_block_diagram_v2.svg)

A network controller reads a layer table and runs either convolution or max pooling for each stage. Both share the same DDR2 interface.

The controller steps through each output row in groups of up to eight positions and through filters in groups of up to 24. The postprocessor adds bias, applies a Q20 approximation of the Leaky ReLU slope to negative values on enabled layers, and shifts by the layer's scale. It rounds to nearest even and saturates to signed INT8. [Tile controller](hardware/8x24_array/rtl/Tile_Controller.sv) · [Postprocessor](hardware/8x24_array/rtl/PostProcessor.sv)

**DDR2 request overhead.** DDR2 reads can stall the array while input rows load, so I batched the reads to reduce handshake overhead. In a separate 8×8 XSim benchmark at 100 MHz, batching cut the time spent waiting for input-row loads across all nine convolutions from 1,094 ms to 90 ms. The single-row baseline took 1,666 ms total with a serialized load, compute, and write schedule.

## Verification
The 8×8, 8×16, and 8×24 RTL each matched the integer software reference byte for byte across all 15 stages of a 416×416 validation image. [8×8 log](reports/2026-12-02-full416-inference/run2.log) · [8×16 log](reports/2026-12-02-full416-8x16.log) · [8×24 log](reports/2026-12-02-array-scaling/8x24-xsim.log)

On hardware, `demo.py run --check` compares the predictions read back from the board with the integer reference. An offline check of the saved 416×416 demo capture returned `MATCH` for all 71,825 output bytes. The bitstream ID for that capture is unrecorded.

Unit-level benches cover the [MAC](hardware/testbench/MAC_tb.sv), [systolic array](hardware/testbench/SystolicArray_tb.sv), [tile controller](hardware/testbench/Tile_Controller_tb.sv), [system controller](hardware/testbench/SystemController_tb.sv), and [postprocessor](hardware/testbench/PostProcessing_tb.sv).

## Model and quantization
I chose Tiny YOLOv2, a single-stage object detector, for its small size and practical use. My 416×416 configuration has nine convolution and six max-pooling stages, then sends a 13×13×425 prediction tensor to the host for decoding and non-maximum suppression.

To fit the hardware, I **quantized the model to INT8**. I folded batch normalization into each convolution, then applied post-training quantization with one power-of-two scale per layer's weight tensor and one per activation tensor. I calibrated the activation scales on 64 COCO128 training images with 10% headroom. [Quantization script](software/model_tools/quantize_int8.py)

I evaluated FP32 and simulated INT8 on the same 100 validation images. A detection counted as correct when the class matched and box IoU was at least 0.50.

| Software model | Images | Precision | Recall | F1 |
| --- | ---: | ---: | ---: | ---: |
| Tiny YOLOv2 FP32 | 100 | 37.7% | 31.8% | 34.5% |
| Tiny YOLOv2 INT8 quantization simulation | 100 | 35.1% | 30.2% | 32.5% |

INT8 lowered F1 by 2.0 percentage points on this 100-image sample.

## Results

### Frame latency and array scaling
I timed one 416×416 frame from network start to done in RTL simulation at 100 MHz with preloaded simulated DDR. The interval covers convolution and pooling. On-board latency remains unmeasured.

| Array | Engine cycles per frame | Latency per frame | Speedup vs. 8×8 | Scaling efficiency |
| --- | ---: | ---: | ---: | ---: |
| **8×8** | 66,999,701 | **670.00 ms** | 1.00× | 100% |
| 8×16 | 37,486,852 | 374.87 ms | 1.79× | 89% |
| 8×24 | 29,455,527 | 294.56 ms | 2.27× | 76% |

Scaling efficiency is speedup divided by the MAC-count scaling factor. The 8×24 array cut frame latency by **56%** versus 8×8. Conv7 and Conv8 accounted for roughly two-thirds of the additional time saved moving from 8×16 to 8×24, while pooling times were essentially unchanged.

![Per-layer simulated latency for the 8×8, 8×16, and 8×24 arrays](reports/2026-12-02-array-scaling/layer-latency.png)

Per-stage timing logs are in [`reports/2026-12-02-array-scaling/`](reports/2026-12-02-array-scaling/).

### Array efficiency
The nine convolutions total **2.703 GMACs per frame**, summing `H × W × Cin × Cout × K²` over the 416×416 layer table ([`planar_network_416.mem`](hardware/8x24_array/rtl/planar_network_416.mem)). At 192 MACs and 100 MHz, the 8×24 array peaks at **19.2 GMAC/s**, for an ideal convolution time of **140.8 ms**. The simulated **294.6 ms** frame delivers **9.18 GMAC/s, or 48% of peak**, with pooling, data movement, and control included in elapsed cycles.

### Laptop CPU baseline
FP32 Tiny YOLOv2 took **36.4 ms/frame (median)** on an AMD Ryzen 7 8845HS using OpenCV DNN 4.13.0 with eight threads. I timed 50 forward passes after five warmups on a preprocessed 416×416 image, excluding image preparation and host post-processing. The CPU median was about one eighth of the 8×24 RTL-simulated frame latency. Energy per frame remains unmeasured.

### Resources and timing
The table includes out-of-context engine runs and both full-board builds with DDR2 and peripherals. The 8×24 full-board utilization comes from before post-route optimization. Its timing comes from the optimized build.

| Metric | 8×8 engine | 8×16 engine | 8×24 engine | 8×8 full board | 8×24 full board |
| --- | ---: | ---: | ---: | ---: | ---: |
| LUTs / 63,400 | 7,506 | 13,660 | 19,352 | 13,054 | 24,111 |
| FFs / 126,800 | 5,183 | 9,918 | 14,013 | 10,507 | 18,489 |
| BRAM tiles / 135 | 48 | 80 | 112 | 49.5 | 113.5 |
| DSPs / 240 | 73 | 137 | 201 | 73 | 201 |
| Worst setup slack | +0.174 ns | +0.190 ns | +0.051 ns | +0.009 ns | +0.037 ns |
| Worst hold slack | +0.075 ns | +0.095 ns | +0.013 ns | +0.033 ns | +0.024 ns |

The routed 8×24 engine utilized **30.52%** of LUTs, **11.05%** of FFs, **82.96%** of BRAM tiles, and **83.75%** of DSPs.

The full-board 8×8 timing report covers all internal endpoints. Three inputs and 19 outputs lacked external delay constraints. Raw report: [`utilization.rpt`](reports/pico_100mhz_routed/utilization.rpt).

### Further scaling: experimenting with 13×24
With DSP usage at 84% and LUT usage underutilized at 31%, I tested a 13×24 array with 120 additional LUT-based MACs.

It reached **204.07 ms/frame** in RTL simulation at 100 MHz, a **31% latency reduction** from 8×24. The routed engine used **37,161 LUTs, 21,906 FFs, 112 BRAM tiles, and 199 DSPs**. Setup timing is unresolved at **−0.127 ns**.

Further scaling may yield diminishing returns as BRAM and memory bandwidth become limiting factors.

## Limitations and next steps
- Effective throughput is 48% of peak over the simulated frame. Per-layer profiling would quantify the time spent on memory access, compute, and control.
- The PC decodes detections, so the FPGA sends the frame and prediction tensor over UART.
- Ethernet could increase transfer throughput for continuous inference, with additional FPGA resource and timing costs.
- The OV7670 captures 640×480 (0.3 MP) frames.
- The 13×24 design still has a setup timing violation at 100 MHz.
- The 100-image evaluation reports precision, recall, and F1. Full-dataset mAP remains unmeasured.

## How to run the project
1. Connect the OV7670 camera to the Nexys A7-100T using the board pin constraints and connect the board's USB UART to the PC. Program the [8×24 bitstream](hardware/8x24_array/PicoTPU_Top.bit). [Pin constraints](hardware/board/PicoTPU_Top.xdc)
2. Extract the 416×416 INT8 model bundle. In the commands below, replace `MODEL_DIR` with the folder containing `weights.int8.bin`, `biases-416.int64.bin`, `format-416.json`, and `manifest.json`. Run the commands from the repository root.
3. When prompted, press **BTNC** once to capture, then again to run inference.

```powershell
python -m pip install -r software/requirements.txt
python -m serial.tools.list_ports
python software/model_tools/install_v1_model.py "MODEL_DIR" --size 416
$env:PICOTPU_ARRAY = "8x24"
python software/golden/planar.py --size 416
python software/demo.py --port PORT upload
python software/demo.py --port PORT run --check
```

Replace `PORT` with the board's serial port. The viewer updates with each capture, checks the retrieved predictions against the integer software reference, and saves `demo_out/frame.png` and `demo_out/detections.png`. Press **Q** or **Esc** to quit, or add `--no-show` for one capture without a window.