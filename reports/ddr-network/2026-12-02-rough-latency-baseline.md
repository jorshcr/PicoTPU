# Tiny YOLOv2 rough latency baseline | 2026-12-02

**1,666.17 ms per 416×416 frame (0.60 FPS).** Full nine-layer XSim timing run before row-descriptor batching or next-row prefetch. This records the rough DDR model run discussed in the design review.

## Measured schedule

|Conv (times in ms)|Input read/wait|Weights|Pool/write/wait|Compute + other|Total|
|---:|---:|---:|---:|---:|---:|
|1|4.07|0.00|15.99|22.06|42.13|
|2|10.64|0.01|8.01|36.34|55.00|
|3|15.96|0.03|4.01|33.75|53.75|
|4|28.13|0.12|1.99|34.91|65.16|
|5|49.19|0.48|1.08|39.09|89.83|
|6|92.24|1.89|0.84|38.71|133.68|
|7|368.83|7.49|1.39|154.10|531.82|
|8|368.81|7.47|0.70|153.73|530.71|
|9|155.64|0.37|0.58|7.50|164.10|
|Total|1093.53|17.86|34.59|520.20|1666.17|

Verified command counts: 3828540 reads, 403754 masked writes.

The first three timing columns count engine clocks during B's input, weight and output requests. They include handshake waits. Compute + other is the remaining elapsed time and includes feed, drain and control. Output includes simulated pooling. Rounded components can differ from the total by 0.01 ms.

## FSM behavior in this run

| Block | Sequence and completion boundary |
|---|---|
| LayerController (B) | At layer start, load one group of up to eight filters. For each spatial tile: PREP_TILE → START_TILE → WAIT_TILE → WRITE_TILE. Tile completion triggers writeback. Write acknowledgment releases the tile and advances B. Finish the spatial map before loading the next filter group. |
| Simulation row sequencer / TransferEngine | Reuse resident rows across x. For each missing channel-row, issue one aligned descriptor. TransferEngine goes IDLE → LOAD_INPUT → ACK_INPUT. The sequencer waits for completion and acknowledgment deassertion before the next descriptor. Weights and writes use analogous operation/ack states. |
| MIG_read | IDLE → READ_DATA → WAIT_COMMIT per descriptor. Multiple reads can be outstanding within a row. The async FIFO crosses clock domains. The simulated row sink consumes a 128-bit beat over two engine clocks. Row descriptors do not overlap. |
| TileController (C) | INIT → PRIME → FEED → DRAIN → CAPTURE → POST_WAIT → DONE for full tiles. The next tile starts after B acknowledges the output. No input-row prefetch during compute. |
| Output path | After tile completion, charge modeled pooling service, then run MIG_write through PACK → SEND_DATA → SEND_CMD for each beat and ACK for the completed write. |

## Comparison conditions

Batch 1, INT8, 1×8 spatial tiles × up to eight filters, 100 MHz engine, approximately 81 MHz MIG UI, planar maps with 16-byte row alignment. Pooling uses stride 2 on layers 1–5 and stride 1 on layer 6. Real controller, transfer and FIFO RTL; synthetic data, modeled DDR service and modeled postprocessing/pooling. Frame timing excludes initial host upload and DDR calibration.

For a batching comparison, retain these conditions and compare input wait, layer time and frame time against this table. Layers 7 and 8 each fetched 851,968 channel-rows. For a prefetch comparison, also track input wait exposed outside compute, since overlapping intervals can no longer be added directly.

[Raw XSim log](network-rough.log) · [Counter and coverage checks](summarize.py) · [Network testbench](network_ddr_tb.sv)
