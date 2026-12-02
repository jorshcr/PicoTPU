# Running Tiny YOLOv2 on FPGA

Target: Nexys A7-100T, with INT8 weights and activations and INT32 accumulation.
One reusable accelerator processes the network layer by layer.

## Top-level architecture

```text
  OV7670 camera                         PC: software/host/demo.py
  (Pmod JA/JB)                          upload model, START, STATUS,
       │ PCLK domain                    read frame + output, decode, NMS, draw
       ▼                                          │ USB-UART, 3 Mbaud
┌──────────────────────────── FPGA (ui_clk, 81.25 MHz) ──────────────────────────┐
│                                                                                │
│  SystemController: INIT, WAIT_MODEL, READY, capture, prep, run, DONE           │
│  (BTNC / BTNU, LEDs, 7-segment, STATUS byte)                                   │
│                                                                                │
│  Ov7670Sccb (camera setup)                                                     │
│  Ov7670Capture ──┐                                   UartDdrBridge             │
│  FramePrep ──────┤ port 3 mux                             │ port 2             │
│                  │                                        │                    │
│  InferenceCore   │                                        │                    │
│    A NetworkController (layer table) ──┬─ ConvLayerTop (port 0)                │
│                                        │    B LayerController,                 │
│                                        │    C TileController, 8x8 array        │
│                                        └─ PoolEngine (port 1)                  │
│                  ▼                                        ▼                    │
│               MemArbiter (4 ports) ── MemPort64ToMig ── MIG                    │
└──────────────────────────────────────────┬─────────────────────────────────────┘
                                           ▼
                     DDR2: frame, feature maps (ping-pong), output, model
```

The PC uploads the INT8 model to DDR2 once. A button press or a UART command captures one
640 x 480 RGB565 frame into DDR2, `FramePrep` turns it into the 256 x 256 x 3 network input, and
`InferenceCore` runs the 15 steps of the layer table: controller A starts the convolution layer
(controllers B and C, the systolic array, bias, leaky ReLU and requantization) or the separate
pooling engine for each step, each reading and writing DDR2 through the arbiter. The PC reads
the frame and the 8 x 8 x 425 output and does the box decoding and NMS. Every block is checked
in simulation against `software/golden/int_ref.py`; see `ARCHITECTURE.md` for details and
`hardware/board/README.md` for the board bring-up and the demo.
