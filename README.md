# PicoTPU 8×16 inference engine

Expanding the INT8 systolic array from eight to sixteen filters per tile, while keeping eight spatial lanes, cut simulated 416×416 Tiny YOLOv2 inference latency from **670.00 ms to 374.87 ms** on the Nexys A7-100T design. All 15 network stages matched the integer reference.

## Inference performance

Network start to done in RTL simulation, with pretrained weights and input in simulated DDR and a 100 MHz engine clock.

| Metric | 8×8 | 8×16 | Change |
|---|---:|---:|---:|
| Full inference latency | 670.00 ms | 374.87 ms | **1.79× speedup (44.0% less time)** |
| Engine cycles | 66,999,701 | 37,486,852 | 29,512,849 fewer |
| Conv7 | 179.22 ms | 92.00 ms | 1.95× speedup |
| Conv8 | 177.73 ms | 90.87 ms | 1.96× speedup |

Conv7 and Conv8 together account for **174.08 ms** of the **295.13 ms** saved per inference. Pooling stages ran slightly slower in the 8×16 simulation.

## Routed utilization and timing

Vivado 2024.1 out-of-context implementation of the inference engine on the XC7A100T, with a 100 MHz engine clock and an 81.25 MHz MIG user-interface clock. Resource percentages use the entire FPGA as the denominator.

| Resource | 8×8 | 8×16 | Increase |
|---|---:|---:|---:|
| DSPs | 73 (30.4%) | 137 (57.1%) | +64 |
| BRAM tiles | 48 (35.6%) | 80 (59.3%) | +32 |
| LUTs | 7,506 (11.8%) | 13,660 (21.5%) | +6,154 |

| Routed timing | 8×8 | 8×16 |
|---|---:|---:|
| Worst setup slack | +0.174 ns | +0.190 ns |
| Worst hold slack | +0.075 ns | +0.095 ns |
| Failing setup / hold endpoints | 0 / 0 | 0 / 0 |

The full 8×16 simulation used `8d2d6e8`. Registering the input row offset in `8113a4a` brought 8×16 setup slack from −0.735 ns to +0.190 ns. The 32×32 regression passed in 2,125,287 cycles on both revisions. [Inference simulation runner](hardware/scripts/run_inference_8x16.ps1)
