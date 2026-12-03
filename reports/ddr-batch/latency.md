# Nine-layer XSim latency with strided row batches

416×416 Tiny YOLOv2, 100 MHz engine, same rough DDR2 timing, serialized load/compute/write schedule. C and its five-cycle postprocessing completion model, pooling service, 64-bit row sink and masked writer follow the baseline. B is the pre-prefetch snapshot from cf58a7f. The current transfer engine additionally loads eight INT32 biases per filter group. Synthetic timing benchmark, not a detector accuracy test or board measurement.

| Layer | Before ms | Batched ms | Input wait ms | Weights + biases ms | Pool/write ms | Compute + control ms |
|---:|---:|---:|---:|---:|---:|---:|
| 1 | 42.13 | 41.31 | 3.33 | 0.00 | 15.91 | 22.06 |
| 2 | 55.00 | 49.83 | 5.47 | 0.01 | 8.00 | 36.34 |
| 3 | 53.75 | 43.46 | 5.66 | 0.04 | 4.02 | 33.75 |
| 4 | 65.16 | 43.88 | 6.82 | 0.13 | 2.02 | 34.91 |
| 5 | 89.83 | 46.92 | 6.27 | 0.49 | 1.07 | 39.09 |
| 6 | 133.68 | 47.53 | 6.06 | 1.91 | 0.85 | 38.71 |
| 7 | 531.82 | 186.48 | 23.43 | 7.54 | 1.41 | 154.10 |
| 8 | 530.71 | 184.92 | 22.99 | 7.49 | 0.70 | 153.73 |
| 9 | 164.10 | 18.37 | 9.89 | 0.39 | 0.58 | 7.50 |
| **Total** | 1666.17 | 662.69 | 89.93 | 18.00 | 34.56 | 520.20 |

Input wait fell from 1093.53 ms to 89.93 ms. Reads/writes: (3829284, 403754); the additional 744 reads match the bias blocks exactly. Each batch issues the same spatial row for all channels at the padded plane stride. The bench checks every accepted batch address, every row boundary count and every layer’s output count.

## Look-ahead timing budget (optimization 2 was disabled)

Worst measured one-row batch refills versus available FEED clocks if prefetch starts at the first tile of an output row. All columns are 100 MHz engine clocks. Comparison excludes potential contention with writeback, any fourth-slot allocation delay, and arbitration overhead. A full first-tile FEED is a useful earlier comparison point, not the correctness deadline.

| Layer | Worst refill | First tile FEED | All horizontal tiles FEED | Row FEED minus refill |
|---:|---:|---:|---:|---:|
| 1 | 263 | 27 | 1404 | 1141 |
| 2 | 593 | 144 | 3744 | 3151 |
| 3 | 655 | 288 | 3744 | 3089 |
| 4 | 806 | 576 | 4032 | 3226 |
| 5 | 751 | 1152 | 4608 | 3857 |
| 6 | 730 | 2304 | 4608 | 3878 |
| 7 | 1414 | 4608 | 9216 | 7802 |
| 8 | 2778 | 9216 | 18432 | 15654 |
| 9 | 1414 | 512 | 1024 | -390 |

If the next row is late, C finishes the current tile normally. B stalls in WAIT_TILE_ROWS only when the next tile needs a nonresident window. To measure exposed wait in an overlapped run, count from that boundary to the committed-row handshake.

[Batched log](network_ddr_tb.log) · [Original log](../ddr-network/network-rough.log) · [Testbench](network_ddr_tb.sv) · [Reproduce](run.ps1)
