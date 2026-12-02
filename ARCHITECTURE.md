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
- User concern: expressions such as `k_latched - 1` and `drain_cycles - 1` in `hardware/rtl/SystolicController.sv` may add unnecessary combinational delay to comparisons/control paths and affect timing closure.
- This is an unverified concern, not a measured timing failure. Evaluate the actual synthesized logic and implementation timing reports later.
- Leave the RTL unchanged for now. Do not optimize these expressions proactively; assess their actual timing impact before deciding on changes.

## MAC implementation decision and synthesis comparison (2026-11-14)

Selected one DSP48E1 per MAC for the 64-MAC array. The main `hardware/rtl/MAC.sv` now uses `(* use_dsp = "yes" *)`, the direct signed expression `acc <= acc + inA * inB`, and synchronous accumulator reset. Operand-forwarding registers retain asynchronous reset and pause on clear. Reset must span a rising clock edge to clear the accumulator. No extra compute pipeline stage was added.

Vivado 2024.1 out-of-context synthesis of `Convolution_Engine`, targeting `xc7a100tcsg324-1`. Counts below cover the whole engine, including both buffers and output registers. Timing was reported after synthesis with a 10 ns clock (100 MHz), not after placement/routing; the clock constraint was applied after `synth_design` in these comparison scripts.

| MAC mapping | LUTs | Flip-flops | DSP48E1 | BRAM36 | Estimated worst setup slack |
|---|---:|---:|---:|---:|---:|
| Original fabric multiply/accumulate | 6,261 | 5,268 | 0 | 64 | +0.485 ns |
| Separate DSP multiply and DSP accumulate | 364 | 3,220 | 128 | 64 | -0.870 ns |
| **Selected fused DSP multiply/accumulate** | **364** | **3,220** | **64** | **64** | **+2.010 ns** |
| DSP multiply, fabric accumulate | 2,410 | 5,268 | 64 | 64 | -0.532 ns |

The selected mapping improved estimated setup slack by **1.525 ns versus the original fabric design**, while reducing LUT usage and using 64 of 240 available DSPs. This assisted preliminary timing and motivated the choice; it does not establish routed timing closure or a measured maximum frequency. The controller subtraction expressions were not changed.

The fused and hybrid variants each passed all 10 integrated engine tile tests, including signed boundary data and consecutive tiles without external reset. This is functional RTL simulation, not exhaustive equivalence or post-route verification.

Preserved experiment scripts, source variants, checkpoints, and reports:
- Original: [utilization](hardware/synth_resource_check/utilization.rpt), [timing](hardware/synth_resource_check/timing_synthesis.rpt).
- Two-DSP: [utilization](hardware/synth_dsp_variant/utilization.rpt), [timing](hardware/synth_dsp_variant/timing_synthesis.rpt), [MAC](hardware/synth_dsp_variant/MAC.sv).
- Selected fused DSP: [utilization](hardware/synth_dsp_fused/utilization.rpt), [timing](hardware/synth_dsp_fused/timing_synthesis.rpt), [MAC](hardware/synth_dsp_fused/MAC.sv).
- DSP plus fabric: [utilization](hardware/synth_dsp_lut/utilization.rpt), [timing](hardware/synth_dsp_lut/timing_synthesis.rpt), [MAC](hardware/synth_dsp_lut/MAC.sv).

Reports are historical snapshots. Scripts reference shared source files, so rerunning them after subsequent RTL changes can produce different results.

## System architecture target

The Nexys A7 captures one OV7670 frame on the first button press and runs Tiny YOLOv2 on the second. A system FSM sequences capture, inference, and transfer of the saved frame and raw predictions to the PC. The PC decodes detections, applies non-maximum suppression, and draws boxes and labels.

| Controller | Responsibility | Completion |
| --- | --- | --- |
| A — network | Follows the fixed layer order, starting B for convolutions and the pooling engine for pooling. | Final predictions are stored. |
| B — convolution layer | Moves inputs, weights, and outputs through the shared DDR2 MIG interface. Walks the spatial tiles for each filter group, reusing its weights and starting C for each tile. | The final tile's output writes are accepted. |
| C — tile | Runs the 8×8 output-stationary systolic array for the requested active rows, columns, and dot-product length. Postprocesses each diagonal as it finishes. | The processed tile is valid and held until B acknowledges it. |

Array rows represent output pixel positions and columns represent output channels. The engine uses INT8 operands and INT32 accumulation. DDR2 holds the original frame separately from inference buffers so the PC receives the image that produced the detections.

The initial design runs operations sequentially for simple RTL. Buffer layouts, PC transport, and detailed state machines remain implementation choices.


## Proposed spatial tiles for stride-2 max-pooling

For convolution followed by 2×2 stride-2 max-pooling, map the eight array rows to two image rows of four adjacent positions each. Keep eight filters per tile. After INT8 requantization, reduce spatial lanes {0,1,4,5} and {2,3,6,7} independently per filter. A full tile writes 16 bytes. Keep the 1×8 spatial layout for other layers. This fused path is proposed, pending RTL and simulation.

B advances by four columns and two rows and provides a spatial validity mask at boundaries. For 3×3 convolution, Spatial_Window_Generator and Line_Buffer need four resident rows and conflict-free reads of four adjacent pixels from each of two rows per feed clock. C retains its existing feed length and diagonal timing. Pool by valid spatial index and filter, then acknowledge after pooled writes are accepted. A must skip the separate pooling operation for fused layers. Verify partial tiles, signed negative maxima, and DDR output addresses.


## INT8 weight layout in DDR2 and matching input order

Host packing contract: read each layer from `weights.int8.bin` using its manifest offset and OIHW shape. For each group of eight output filters, align the DDR2 base to 16 bytes. Write words in input-channel, kernel-row, kernel-column order (column fastest). For kernel size S, word k = (c*S + ky)*S + kx. At byte address base + 8*k + j, store W[first_filter+j,c,ky,kx] as one signed INT8 byte; zero-fill absent filters in the final group. Lane 0 is bits [7:0]. Do not flip the kernel.

Request byte_count = 8*C*S*S for each group. MIG_Read_Engine writes the low 64-bit half of each 128-bit beat before the high half. Round the next group base up to 16 bytes; alignment padding is outside byte_count. For layer 1, each group contains 27 words (216 bytes), with the next group starting 224 bytes later.

On feed clock k, input lane p supplies the activation at the same (c,ky,kx) for output position p, with convolution padding applied. Thus input lanes span eight spatial positions while weight lanes span eight filters. Reuse the packed group across spatial tiles and images.


## DDR2 inference image and feature-map layout

Place the first inference image at DDR2 byte address `0x0100_0000`, the start of the single feature-map reservation. Store one INT8 byte per sample in `[channel][y][x]` order (input channels R, G, B). Consecutive x positions are adjacent bytes. Set `row_stride = ceil(width / 16) * 16` bytes and `channel_stride = height * row_stride`. For each layer, use its 16-byte-aligned map base: `addr(c,y,x) = map_base + c*channel_stride + y*row_stride + x`. Row padding is outside the logical width. Controller B must preserve input bytes still needed by any filter group. The saved camera frame has separate storage.
