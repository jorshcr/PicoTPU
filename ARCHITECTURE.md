# Tiny YOLOv2 FPGA architecture

## Agreed direction
- Board: Digilent Nexys A7-100T (Artix-7), with external DDR2.
- Model: Tiny YOLOv2 inference, targeting INT8 weights and activations.
- Architecture: one reusable accelerator, configured and reused layer by layer. A dedicated engine per network layer is not planned.
- PC handles image preparation, model loading, prediction decoding, and non-maximum suppression (NMS).

## Proposed data path
```text
DDR2 -> BRAM input/weight tiles -> convolution MAC engine
     -> INT32 accumulation + bias -> hidden-layer Leaky ReLU
     -> requantize to INT8 -> optional max pooling -> DDR2
Repeat for each layer; final predictions return to PC.
```
The final prediction convolution is linear (no Leaky ReLU). Pooling stride and padding must match the model, including its stride-1 pooling layer.

## Starting implementation choices (to validate)
- Fold batch normalization into convolution weights and biases before quantization.
- Start with symmetric signed INT8 and per-layer scales; use INT32 biases/accumulators.
- Requantization uses an integer multiplier and shift with explicitly defined rounding and saturation.
- Calibrate activation ranges using representative images and check detection accuracy. Final-layer precision remains subject to accuracy validation.
- Use tiled transfers and on-chip data reuse. Add double buffering after correctness is established.
- Controller supplies layer dimensions, addresses, filter counts, quantization parameters, and pooling settings.
- Current implementation: an 8x8 output-stationary systolic array with one DSP48E1 per MAC; see the synthesis decision below.

## First milestone
Build a bit-exact quantized software reference, then match the first convolution in RTL using BRAM-resident data. Progress through activation/pooling, two layers, DDR2 integration, and the full network. Compare intermediate outputs against the reference. The RGB first layer has 27 products per output; later 3x3 layers have 9 times the input-channel count.

This note records the side-chat design direction; no model quantization or hardware implementation has been completed by that discussion.

## Deferred timing evaluation (2026-11-14)
- User concern: expressions such as `k_latched - 1` and `drain_cycles - 1` in the former `SystolicController.sv` (now `hardware/rtl/TileController.sv`) may add unnecessary combinational delay to comparisons/control paths and affect timing closure. TileController now compares `rd_addr != k_latched` and `drain_count == 1` instead; the concern still applies to its comparison and decrement paths.
- This is an unverified concern, not a measured timing failure. Evaluate the actual synthesized logic and implementation timing reports later.
- Leave the RTL unchanged for now. Do not optimize these expressions proactively; assess their actual timing impact before deciding on changes.

## MAC implementation decision and synthesis comparison (2026-11-14)

Selected one DSP48E1 per MAC for the 64-MAC array. The main `hardware/rtl/MAC.sv` now uses `(* use_dsp = "yes" *)`, the direct signed expression `acc <= acc + inA * inB`, and synchronous accumulator reset. Operand-forwarding registers retain asynchronous reset and pause on clear. Reset must span a rising clock edge to clear the accumulator. No extra compute pipeline stage was added.

Vivado 2024.1 out-of-context synthesis of `ConvEngineTop`, targeting `xc7a100tcsg324-1`. Counts below are a historical snapshot of `ConvEngineTop` as it was then; its port list and contents have changed since, so they do not describe the current module. Timing was reported after synthesis with a 10 ns clock (100 MHz), not after placement/routing; the clock constraint was applied after `synth_design` in these comparison scripts.

| MAC mapping | LUTs | Flip-flops | DSP48E1 | BRAM36 | Estimated worst setup slack |
|---|---:|---:|---:|---:|---:|
| Original fabric multiply/accumulate | 6,261 | 5,268 | 0 | 64 | +0.485 ns |
| Separate DSP multiply and DSP accumulate | 364 | 3,220 | 128 | 64 | -0.870 ns |
| **Selected fused DSP multiply/accumulate** | **364** | **3,220** | **64** | **64** | **+2.010 ns** |
| DSP multiply, fabric accumulate | 2,410 | 5,268 | 64 | 64 | -0.532 ns |

The selected mapping improved estimated setup slack by **1.525 ns versus the original fabric design**, while reducing LUT usage and using 64 of 240 available DSPs. This assisted preliminary timing and motivated the choice; it does not establish routed timing closure or a measured maximum frequency. The controller subtraction expressions were not changed.

The fused and hybrid variants each passed all 10 integrated engine tile tests, including signed boundary data and consecutive tiles without external reset. This is functional RTL simulation, not exhaustive equivalence or post-route verification.

The experiment folders (`synth_resource_check/`, `synth_dsp_variant/`, `synth_dsp_fused/`, `synth_dsp_lut/`) with their scripts, MAC variants, checkpoints and reports were never committed to this repository, so the table above is the only record. The selected fused-DSP MAC is `hardware/rtl/MAC.sv`. The only synthesis script in the repo is `hardware/synth_postprocessing/` (PostProcessor alone).

## System architecture target

The Nexys A7 captures one OV7670 frame on the first button press and runs Tiny YOLOv2 on the second. A system FSM sequences capture, inference, and transfer of the saved frame and raw predictions to the PC. The PC decodes detections, applies non-maximum suppression, and draws boxes and labels.

| Controller | Responsibility | Completion |
| --- | --- | --- |
| A: network | Follows the fixed layer order, starting B for convolutions and the pooling engine for pooling. | Final predictions are stored. |
| B: convolution layer | Moves inputs, weights, and outputs through the shared DDR2 MIG interface. Walks the spatial tiles for each filter group, reusing its weights and starting C for each tile. | The final tile's output writes are accepted. |
| C: tile | Runs the 8×8 output-stationary systolic array for the requested active rows, columns, and dot-product length. Postprocesses each diagonal as it finishes. | The processed tile is valid and held until B acknowledges it. |

Array rows represent output pixel positions and columns represent output channels. The engine uses INT8 operands and INT32 accumulation. DDR2 holds the original frame separately from inference buffers so the PC receives the image that produced the detections.

The initial design runs operations sequentially for simple RTL. Buffer layouts, PC transport, and detailed state machines remain implementation choices.


## DDR data layout

Copied from `software/golden/int_ref.py`, which is the source of truth.

- Memory is addressed in 8-byte words. Byte 0 of a word is bits [7:0].
- Feature map with H rows, W columns, C channels, XB = ceil(W / 8):
  word(y, xb, c) = base + (y * XB + xb) * C + c.
  Lane l (bits [8l+7:8l]) holds pixel x = 8 * xb + l. Lanes with x >= W are zero.
- Weights for filter group g (filters 8g..8g+7), K_WORDS = KS * KS * Cin:
  word = w_base + g * K_WORDS + k, with k = (c * KS + ky) * KS + kx (kernel column fastest,
  then kernel row, then channel; the order SpatialWindowGen feeds). Lane f holds filter 8g + f.
  Filters past Cout are zero. The kernel is not flipped.
- Input buffer word k of a tile holds, in lane l, the input pixel at (y + ky - KS // 2,
  8 * xb + l + kx - KS // 2), channel c, for that same k; zero outside the image.
- Biases: 8 int32 per group in 4 words at b_base + 4g + i.
  Filter 8g + 2i is in bits [31:0], filter 8g + 2i + 1 in bits [63:32].
  Filters past Cout have bias 0.
- One 128-bit MIG word n holds 8-byte word 2n in bits [63:0] and word 2n + 1 in
  bits [127:64].

## Convolution layer path (DDR to DDR)

`ConvLayerTop` runs one layer: `LayerController` (controller B) loops over filter group, output row and x-block; `TransferEngine` performs the DDR ops through `WeightBiasLoader` (weights, biases, shift), `InputTileLoader` with `Im2colWordBuilder` (im2col input tile through three 1024 x 64 stage RAMs) and the output tile write; `ReadRouter` tags each read in flight (at most 15) with its destination. All DDR clients use the 8-byte-word memory port (`m_req_*`, `m_rsp_*`; reads return in order, responses have no backpressure). `MemArbiter` lets four clients share that port (0 conv layer, 1 pool engine, 2 UART loader, 3 camera writer): round-robin grant held until accepted, and a 32-deep requester-ID FIFO routing each in-order read response back to its issuer. `MemPort64ToMig` adapts the shared port to the 7-series MIG user interface, one MIG command per 8-byte access, accepting one request per clock: a command FIFO keeps request order, write data beats stream into the MIG write FIFO ahead of their commands, and a 32-deep tag FIFO selects the 64-bit half of each read.

Verification: `software/golden/gen_layer_tests.py` writes the fixtures in `hardware/testbench/data/conv_layer/`; `ConvLayer_tb` runs them through `ConvLayerTop`, `MemArbiter` (port 0), `MemPort64ToMig` and the `MigUiModel` simulation model (random stalls and read latency) and compares the output region word by word.

## Pooling engine

`PoolEngine.sv` runs one 2x2 max pool DDR to DDR through one memory port (MemArbiter port 1 in InferenceCore). For each output word (one output block, one channel) it reads up to four input words, (r0, b0), (r1, b0), (r0, b1), (r1, b1), waits for them, and writes one word; `PoolWordMax.sv` takes the vertical max, then the horizontal max with lane compaction. Stride 2 uses rows 2y, 2y+1 and blocks 2xb, 2xb+1 and floors odd sizes. Stride 1 uses rows y, y+1 and blocks xb, xb+1, with the bottom row and right column padded with -128. Output lanes past W_out are zero. Cost is about 25 clocks per output word, about 1.7M clocks for all six pools of the 256 x 256 network. Fixtures: `software/golden/gen_pool_tests.py`, testbench `PoolEngine_tb.sv`.

## Network controller and InferenceCore

`NetworkController.sv` (controller A) holds the layer table in a `$readmemh` ROM (`TABLE_FILE`, `NUM_STEPS` rows of 160 bits in the `export_ddr.py` field order). Per row: read and latch the row, pulse start to ConvLayerTop (type 0) or PoolEngine (type 1) with the row's config, wait for layer_done, wait for MemPort64ToMig `idle` so the step's output is in DDR, pulse `step_done`, ack the engine, next row. After the last row `net_done` goes high; an engine error stops the run with `net_error` and `error_step` = the failing row (`net_done` is also high). `InferenceCore.sv` wires NetworkController, ConvLayerTop, PoolEngine and MemArbiter (conv port 0, pool port 1, ports 2 and 3 brought out for the UART loader and camera writer). The idle wait covers all four arbiter ports, so a busy client on port 2 or 3 can delay a step's ack until a gap in its traffic. Reduced-network test: `software/golden/gen_net_tests.py` and `InferenceCore_tb.sv`.

Real network in simulation: `software/golden/gen_real_tests.py` writes `hardware/sim/real_network/` (gitignored: model_256.bin placed at its mapped addresses, one val2017 image prepared by `int_ref.preprocess`, int_ref's output of every step), and `InferenceCore_real_tb.sv` runs all 15 steps against a 128 MB MigUiModel (`MEM_WORDS = 2^23`). It matches `int_ref.run_network` at every step. 52,962,397 clocks per frame, 652 ms at the 81.25 MHz MIG user clock, under the model's random 8 to 20 clock read latency and 25% ready stalls; the two 8 x 8 convs with 512 and 1024 input channels take 48% of it. About 26 s of Verilator time.

## Network memory map (256 x 256)

Generated by `software/golden/export_ddr.py` (details in its docstring). Addresses are 8-byte word addresses; every region starts on a 4096-word boundary, so on a 128-bit MIG word.

| Region | Base (word) | Base (byte) | Words | Contents |
|---|---:|---:|---:|---|
| FRAME | 0x000000 | 0x0000000 | 76,800 | Saved camera frame, 640 x 480 RGB565 |
| FMAP_A | 0x013000 | 0x0098000 | 131,072 | Ping-pong feature map A; holds the 256 x 256 input image |
| FMAP_B | 0x033000 | 0x0198000 | 131,072 | Ping-pong feature map B |
| OUTPUT | 0x053000 | 0x0298000 | 3,400 | Final 8 x 8 x 425 int8 logits (2 fractional bits) |
| BIAS | 0x054000 | 0x02A0000 | 1,488 | Biases of the 9 conv layers |
| WEIGHTS | 0x055000 | 0x02A8000 | 1,403,766 | Weights of the 9 conv layers |

Feature maps are sized for the largest map (conv 1 output, 256 x 256 x 16). Step i reads the buffer step i-1 wrote; the last conv writes OUTPUT. `models/tiny-yolov2-int8/model_256.bin` holds BIAS through WEIGHTS (not committed; regenerate with `quantize_int8.py` then `export_ddr.py`). `hardware/rtl/layer_table_256.mem` has one 160-bit row per step (9 convs, 6 maxpools); its field layout is in the export script and the file header.

Network input (`int_ref.preprocess`): pixel-center nearest-neighbour resize to 256 x 256, src = ((2 * dst + 1) * src_size) // 512 per axis, BGR to RGB, q = round(v * 64 / 255).

## DDR2 MIG configuration and bring-up (Nexys A7-100T)

`hardware/board/mig/mig_nexys_a7.prj` is Digilent's Nexys A7-100T board-file `mig.prj` (D.0/1.3) with three recorded changes: native port instead of AXI, system clock "No Buffer" (driven by a clock wizard, since E3 cannot feed two input buffers), and the module name `mig_ddr2`. Ordering was already Strict.

| Parameter | Value (from the .prj) |
|---|---|
| Memory | MT47H64M16HR-25E, x16, 128 MB, 13 row / 10 column / 3 bank bits, BANK_ROW_COLUMN |
| Memory clock | 3077 ps, 325 MHz (DDR2-650) |
| PHY ratio | 4:1, so ui_clk = 81.25 MHz |
| System clock | 99.997 MHz input, MMCM VCO 1200 MHz; No Buffer, from clk_wiz_mig (100 MHz from E3) |
| Reference clock | 200 MHz, No Buffer, from clk_wiz_mig |
| APP_ADDR_WIDTH | 27 = rank 1 + bank 3 + row 13 + column 10 |
| app_addr unit | one 16-bit DQ word (2 bytes); a 128-bit BL8 access covers 8 units, so {word128, 3'b000} |
| App data / mask | 128 bits (2 x 4 x 16) / 16 bits, mask bit 1 = byte not written |

These match `MemPort64ToMig.sv` as written. `hardware/board/mig_test/` holds the bring-up design (pattern tester on arbiter port 0, LEDs, 7-segment, debounced BTNC), simulated by `MigTestCore_tb.sv`; build and programming steps are in `hardware/board/README.md`.

## USB-UART link to DDR (UartDdrBridge)

`UartDdrBridge.sv` (MemArbiter port 2, ui_clk) connects the Nexys A7 USB-UART (FTDI, 3 Mbaud: 27 clocks per bit at 81.25 MHz, +0.31%; 921600 baud fallback with 88, +0.18%) to DDR. Submodules: `UartRx`, `UartTx`, `UartFrameParser`, `UartResponseSender`, `WordFifo32`.

| Direction | Frame |
|---|---|
| PC to FPGA | 0xA5, cmd, addr (3 bytes LE, word address), count (2 bytes LE, words), payload (WRITE: count x 8 bytes LE), checksum (sum of bytes after 0xA5, mod 256) |
| FPGA to PC | 0x5A, cmd, 0x06 ACK or 0x15 NAK, extra, data (READ: count x 8 bytes), checksum (sum of bytes after 0x5A) |

| Command | Count | ACK extra / data |
|---|---|---|
| 0x01 PING | ignored | "YOLO", version 0x01 |
| 0x02 WRITE | 1..512 | none; nothing is written before the checksum passes |
| 0x03 READ | 1..65535 | count x 8 data bytes, streamed |
| 0x04 START | ignored | none; start_pulse for one clock |
| 0x05 STATUS | ignored | status_in byte |

NAK extra is a reason byte: 1 checksum, 2 bad count, 3 unknown command. A partial frame is dropped after a framing error or a 2^24-clock (206 ms) gap; the PC retries frames that get no response. One frame is outstanding at a time. READ keeps reads in flight within the free space of the 32-word response FIFO, so responses never wait. `software/host/fpga_link.py` is the PC side (pyserial), with `--loopback-sim` using a Python model of the bridge.

## OV7670 camera path (capture and FramePrep)

The camera path brings one frame into DDR and turns it into the network input; `int_ref.frame_prep` is the reference.

- `Ov7670Sccb` (ui_clk) writes the register table `ov7670_rgb565_vga.mem` once after reset over SCCB at 100 kHz: soft reset, a 10 ms wait, then RGB565 VGA with PCLK = XCLK = 24 MHz. The values are from the Linux `ov7670.c` driver, with three changes noted in the file.
- `Ov7670Capture` captures one frame per request into the FRAME region through MemArbiter port 3.
  - The request crosses into PCLK, and `Ov7670FrameGrab` waits for the next VSYNC, then packs four RGB565 pixels per 8-byte word: word = base + 160y + x/4, pixel x%4 in bits [16i+15:16i].
  - Words cross back to ui_clk through `AsyncFifo` (32 words, Gray-coded pointers, 2-flop synchronizers, plain RTL).
  - Done and the error flags cross back through 2-flop synchronizers. The error covers a FIFO overflow or a short frame.
- `FramePrep` (ui_clk) reads the frame and writes the 256 x 256 x 3 int8 map in the int_ref layout to FMAP_A, the network input.
  - Resize: source y = floor(dy * 480 / 256) and source x = floor(dx * 640 / 256), so one block of 8 outputs needs 5 frame words.
  - Color: RGB565 is expanded by bit replication, then each channel becomes q = (v + 2) >> 2, which equals round(v * 64 / 255) for every 8-bit v.
  - It shares port 3 with capture through a mux that selects FramePrep while it is busy; the two never run at the same time.
- The hardware input path costs a little accuracy against the BGR nearest-neighbour path: on the 100-image val2017 set, F1 is 27.48% against 28.15% (eval_network.py).

## Full system (system_top, SystemController)

`hardware/board/system/SystemCore.sv` joins the camera path, `InferenceCore` and `UartDdrBridge` on one MemArbiter: port 0 conv, port 1 pool, port 2 the UART bridge, port 3 capture or FramePrep through the mux.

- `SystemController` (ui_clk) sequences the demo. Its states, with the codes shown on the display and in STATUS: 0 INIT (wait for DDR2 calibration and the SCCB table), 1 WAIT_MODEL, 2 READY, 3 START_CAPTURE, 4 WAIT_CAPTURE, 5 START_PREP, 6 WAIT_PREP, 7 CAPTURED, 8 START_RUN, 9 WAIT_RUN, A DONE (then back to READY).
- Commands reuse the bridge's START frame, with a mode in its address field: 1 MODEL_LOADED, 2 CAPTURE, 3 RUN, 4 CAPTURE_RUN. BTNC captures in READY and runs in CAPTURED; BTNU captures and runs.
- STATUS byte: bits 3:0 the state code, or the error step while bit 5 (error) is set (15 = capture error); bit 4 last run done; bit 6 model loaded; bit 7 frame ready.
- The run time is counted in ui_clk cycles and shown in milliseconds; the PC measures its own time from the STATUS polls.
- `SystemCore_tb` runs the whole flow (SCCB, model upload over the UART, MODEL_LOADED, two BTNC presses, STATUS polling, output read back) with a reduced 256 x 256 network and checks the output against int_ref.

## Design decisions (dev and master merge, 2026-12-02)

Agreed between both contributors when master (6428300..cf58a7f) was merged into dev.

- **One clock domain, the MIG ui_clk (81.25 MHz), with MemArbiter and MemPort64ToMig as the only path to the MIG.** The conv layer, pool engine, UART loader and camera writer all share DDR through one port, with no clock-domain crossings to verify.
- **The int_ref.py feature-map layout ([row][x-block][channel], 8 x-pixels per 8-byte word) and the export_ddr.py memory map.** These are what the bit-exact network simulation, PoolEngine and the UART host tool already use, and each word feeds 8 array rows directly.
- **Weight k-order k = (c * KS + ky) * KS + kx, taken from SpatialWindowGen.** There is now one order for every feeder (the im2col path today, SpatialWindowGen next) and for int_ref.pack_weights.
- **Input size 256 x 256.** The quantized model was fitted and checked for accuracy at 256 (8 x 8 output grid).
- **PoolEngine stays a separate DDR-to-DDR step.** It is built and bit-exact. The combined conv and pool tile below remains a proposal.
- **LineBuffer.sv and SpatialWindowGen.sv are in rtl/ and tested by SpatialWindowGen_tb, but are not yet wired into ConvLayerTop.** MIG_read.sv and MIG_write.sv moved to hardware/experimental/ (see its README).

### Second merge (master d3cd110, 2026-12-02): open items for discussion

Master added a complete planar inference engine (`inference_top`, `ConvLayerSystem`, `WindowRowLoader`, batched `MIG_read`, planar `PoolEngine`, `LayerController` and `TransferEngine`). It is bit-exact against int_ref, but it uses the planar CHW layout, a separate engine clock, direct MIG access and an XPM FIFO, so it was kept whole in `hardware/experimental/planar_engine/` rather than replacing the build's modules. Its testbenches run in the regression.

- **Conv throughput.** The planar engine needs 24.3 M engine clocks for the 256 network against 53.0 M ui_clk clocks for `InferenceCore`, with a faster memory model (see the experimental README). A likely main cause, not yet profiled, is DDR reads: it reads each input row once into `LineBuffer` and feeds the array through `SpatialWindowGen`, while `ConvLayerTop`'s `InputTileLoader` reads three x-blocks per kernel row for every output block, so a 3x3 layer reads each input word about 9 times. The open question is whether to port `WindowRowLoader`, `LineBuffer` and `SpatialWindowGen` to the int_ref layout behind `MemArbiter` (keeping these decisions), or to revisit the layout and clock decisions.
- **Batched multi-row reads and separate bias reads** (`MIG_read`, `TransferEngine` in the experimental group) are the same kind of DDR efficiency gain, and would come with that port.

## Proposed spatial tiles for stride-2 max-pooling (Proposed, not built)

For convolution followed by 2×2 stride-2 max-pooling, map the eight array rows to two image rows of four adjacent positions each. Keep eight filters per tile. After INT8 requantization, reduce spatial lanes {0,1,4,5} and {2,3,6,7} independently per filter. A full tile writes 16 bytes. Keep the 1×8 spatial layout for other layers. This fused path is proposed, pending RTL and simulation.

B advances by four columns and two rows and provides a spatial validity mask at boundaries. For 3×3 convolution, SpatialWindowGen and LineBuffer need four resident rows and conflict-free reads of four adjacent pixels from each of two rows per feed clock. C retains its existing feed length and diagonal timing. Pool by valid spatial index and filter, then acknowledge after pooled writes are accepted. A must skip the separate pooling operation for fused layers. Verify partial tiles, signed negative maxima, and DDR output addresses.
