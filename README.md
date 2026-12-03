# PicoTPU 8×24 inference engine

The 8×24 array processes eight spatial positions against 24 filters per tile. All three array sizes matched the integer reference at every stage of a 416×416 Tiny YOLOv2 inference. At a simulated 100 MHz, 8×24 finished in **294.56 ms**, reducing latency by **21.4% versus 8×16** and **56.0% versus 8×8**.

| Simulated latency | 8×8 | 8×16 | 8×24 |
|---|---:|---:|---:|
| Conv7 | 179.22 ms | 92.00 ms | 63.84 ms |
| Conv8 | 177.73 ms | 90.87 ms | 64.27 ms |
| Full inference | 670.00 ms | 374.87 ms | 294.56 ms |
| Engine clocks | 66,999,701 | 37,486,852 | 29,455,527 |

Conv7 and Conv8 account for **54.76 ms** of the **80.31 ms** saved over 8×16. Conv1 and pooling show essentially the same latency at both widths. [All 15 layer timings and chart](reports/2026-12-02-array-scaling/README.md)

## Routed resource use and timing

Vivado 2024.1 routed each inference engine out of context for the Nexys A7-100T, targeting a 100 MHz engine clock and an 81.25 MHz MIG user-interface clock.

| Metric | 8×8 | 8×16 | 8×24 |
|---|---:|---:|---:|
| DSPs / 240 | 73 | 137 | 201 (83.8%) |
| BRAM tiles / 135 | 48 | 80 | 112 (83.0%) |
| LUTs / 63,400 | 7,506 | 13,660 | 19,352 (30.5%) |
| Worst setup slack | +0.174 ns | +0.190 ns | +0.051 ns |
| Worst hold slack | +0.075 ns | +0.095 ns | +0.013 ns |

All three engines met timing. Moving from 8×16 to 8×24 cost **64 DSPs and 32 BRAM tiles**, with a smaller timing margin. [8×24 utilization](reports/2026-12-02-array-scaling/routed_util.rpt) · [8×24 timing](reports/2026-12-02-array-scaling/routed_timing.rpt)

The 8×16 full simulation preceded its row-offset timing fix; the 32×32 regression had identical latency before and after the fix. Run the [8×24 inference test](hardware/scripts/run_inference_8x24.ps1) with the default 416 input or use `-Size 32` for the quick regression.
