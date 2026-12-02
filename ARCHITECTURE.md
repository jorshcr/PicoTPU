# PicoTPU architecture

PicoTPU runs INT8 Tiny YOLOv2 inference on a Nexys A7-100T with external DDR2. The default 416×416 network reuses one convolution engine and one max-pooling engine across 15 sequential steps.

## Board hierarchy

```text
PicoTPU_Top
├── inference_engine (inference_top)
│   ├── Network_Controller
│   ├── Convolution_Layer_Top
│   │   ├── Layer_Controller
│   │   ├── Layer_Memory_Interface
│   │   ├── Line_Buffer, Spatial_Window_Generator, InputBuffer
│   │   └── Convolution_Engine
│   │       ├── Tile_Controller
│   │       ├── SystolicArray
│   │       └── PostProcessor
│   ├── PoolEngine
│   └── MemPort64ToMig (pool_port)
├── system_controller
└── peripherals (OV7670 capture, UART, DDR2 MIG, clocks, seven-segment display)
```

## From capture to detections

1. **Capture.** The PC uploads the model over UART. The first button press captures an OV7670 frame. The frame writer stores the RGB565 image and quantized planar RGB input in DDR2.
2. **Schedule.** The second press starts inference. Network_Controller reads each descriptor from the network table, starts convolution or pooling, and waits for completion before advancing.
3. **Convolve.** Layer_Controller scans spatial tiles for each output-filter group. The memory interface loads weights, biases, and input rows. The line buffer and window generator feed an 8×8 output-stationary array for both 1×1 and 3×3 convolutions. Each tile covers up to eight spatial positions and eight output channels. PostProcessor converts INT32 sums to INT8 results for DDR2 writeback.
4. **Pool.** A pooling step reads the preceding feature map from DDR2, applies 2×2 max-pooling at the configured stride, and writes its output map back to DDR2.
5. **Export.** The PC reads the saved frame and raw predictions over UART, decodes detections, applies non-maximum suppression, and draws boxes and labels.

The inference engine runs at 100 MHz. Pooling and DDR transfers run on the 81.25 MHz MIG user clock. Synchronized requests and acknowledgments protect held transfer descriptors and tile results across that boundary. An asynchronous FIFO carries DDR read responses back to the engine.

## PC link

The PC reaches DDR2 through `UartDdrBridge` only during two windows. The first is from calibration until START commits the model upload (STATUS `model_request`). The second is from the end of a run until START releases the results (STATUS `export_active`). Captures and runs start only from BTNC. `software/host/fpga_link.py` documents the frame format and the STATUS bits. `software/golden/planar.py` documents the DDR2 memory map, the planar feature-map layout and the model image format.

## Archived design (dev branch)

The dev branch keeps an earlier single-clock design, archived as is. Everything ran on the MIG ui_clk, and the UART loader, camera writer, convolution and pooling shared DDR2 through one `MemArbiter`. `SystemCore_tb` simulated the whole flow there: SCCB, model upload, capture, run, STATUS and output against `int_ref`.
