# Inference latency | 2026-12-02

416×416 trained-network RTL simulation at 100 MHz. Step indices are zero-based.

| Measured interval | 8×8 | 8×16 | Speedup |
|---|---:|---:|---:|
| First convolution | 43.77 ms | 31.76 ms | 1.38× |
| Step 12 alone (13×13, 1,024 output filters) | 179.22 ms | 92.00 ms | 1.95× |
| Start through step 12 (13 of 15 stages) | 476.42 ms | 275.65 ms | 1.73× |
| Full inference | 670.00 ms | 374.87 ms | 1.79× |

All 15 stages passed. Full inference took 66,999,701 clocks on 8×8 and 37,486,852 clocks on 8×16, reducing latency by 44.0%. The 8×16 simulation used commit 8d2d6e8, before the row-offset register change. The 32×32 regression took exactly 2,125,287 clocks both before and after that change.

| Routed inference engine only | 8×8 | 8×16 with row register |
|---|---:|---:|
| Worst setup / hold slack | +0.174 / +0.075 ns | +0.190 / +0.095 ns |
| DSPs / 240 | 73 | 137 |
| BRAM tiles / 135 | 48 | 80 |
| LUTs / 63,400 | 7,506 | 13,660 |

Sources: [8×16 simulation](2026-12-02-full416-8x16.log), [8×8 simulation](2026-12-02-full416-inference/run2.log), [8×8 implementation](inference_engine_ooc_pool_pipeline/), [8×16 implementation](inference_8x16_row_offset_20261202_143127/).

## Per-layer latency

| Layer | 8×8 (ms) | 8×16 (ms) | Speedup |
|---|---:|---:|---:|
| Conv1 | 43.77 | 31.76 | 1.38× |
| Pool1 | 12.78 | 13.31 | 0.96× |
| Conv2 | 50.18 | 29.88 | 1.68× |
| Pool2 | 6.39 | 6.66 | 0.96× |
| Conv3 | 42.92 | 24.00 | 1.79× |
| Pool3 | 3.32 | 3.48 | 0.95× |
| Conv4 | 42.24 | 22.52 | 1.88× |
| Pool4 | 1.84 | 1.95 | 0.95× |
| Conv5 | 45.54 | 23.68 | 1.92× |
| Pool5 | 0.98 | 1.02 | 0.96× |
| Conv6 | 45.52 | 23.57 | 1.93× |
| Pool6 | 1.70 | 1.83 | 0.93× |
| Conv7 | 179.22 | 92.00 | 1.95× |
| Conv8 | 177.73 | 90.87 | 1.96× |
| Conv9 | 15.85 | 8.35 | 1.90× |
