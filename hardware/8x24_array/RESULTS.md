# 8×24 implementation results

- **Bitstream:** [PicoTPU_Top.bit](PicoTPU_Top.bit), with post-route physical optimization.
- **Full board at 100 MHz:** 24,111 LUTs, 18,489 FFs, 113.5 BRAM tiles, 201 DSPs before post-route optimization. The optimized bitstream’s worst setup / hold slack is +0.037 / +0.024 ns. [Pre-optimization utilization](../../reports/8x24_board/utilization_before_opt.txt) · [Optimized timing](../../reports/8x24_board/timing_post_route_opt.rpt)
- **Inference engine only:** 19,352 LUTs, 14,013 FFs, 112 BRAM tiles, 201 DSPs. Worst setup / hold slack: +0.051 / +0.013 ns. [Utilization](../../reports/2026-12-02-array-scaling/routed_util.rpt) · [Timing](../../reports/2026-12-02-array-scaling/routed_timing.rpt)
- **Simulated inference:** 29,455,527 cycles (294.56 ms at 100 MHz). [XSim log](../../reports/2026-12-02-array-scaling/8x24-xsim.log)

Inference latency covers one 416×416 frame from network start to done in RTL simulation.
