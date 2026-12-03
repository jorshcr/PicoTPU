# Systolic array scaling

All 15 stages passed the integer reference in each RTL simulation. Latencies are differences between consecutive stage completion timestamps at 100 MHz. Totals include the final network-done clock. Ratios above 1 indicate a faster 8×24 result.

| Layer | 8×8 (ms) | 8×16 (ms) | 8×24 (ms) | 8×24 vs 8×16 |
|---|---:|---:|---:|---:|
| Conv1 | 43.77 | 31.76 | 31.76 | 1.00× |
| Pool1 | 12.78 | 13.31 | 13.31 | 1.00× |
| Conv2 | 50.18 | 29.88 | 30.17 | 0.99× |
| Pool2 | 6.39 | 6.66 | 6.66 | 1.00× |
| Conv3 | 42.92 | 24.00 | 19.19 | 1.25× |
| Pool3 | 3.32 | 3.48 | 3.48 | 1.00× |
| Conv4 | 42.24 | 22.52 | 17.58 | 1.28× |
| Pool4 | 1.84 | 1.95 | 1.95 | 1.00× |
| Conv5 | 45.54 | 23.68 | 16.83 | 1.41× |
| Pool5 | 0.98 | 1.02 | 1.02 | 1.00× |
| Conv6 | 45.52 | 23.57 | 16.83 | 1.40× |
| Pool6 | 1.70 | 1.83 | 1.83 | 1.00× |
| Conv7 | 179.22 | 92.00 | 63.84 | 1.44× |
| Conv8 | 177.73 | 90.87 | 64.27 | 1.41× |
| Conv9 | 15.85 | 8.35 | 5.84 | 1.43× |
| **Total** | 670.00 | 374.87 | 294.56 | 1.27× |

![Per-layer latency; panels have separate horizontal scales](layer-latency.png)

Sources: [8×8](../2026-12-02-full416-inference/run2.log), [8×16](../2026-12-02-full416-8x16.log), [8×24](8x24-xsim.log).
