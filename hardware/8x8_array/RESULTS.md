# 8×8 implementation results

- **Bitstream:** [PicoTPU_Top.bit](PicoTPU_Top.bit).
- **Full board at 100 MHz:** 13,054 LUTs, 10,507 FFs, 49.5 BRAM tiles, 73 DSPs. Worst setup / hold slack: +0.009 / +0.033 ns. [Utilization](../../reports/pico_100mhz_routed/utilization.rpt) · [Timing](../../reports/pico_100mhz_routed/corrected.rpt)
- **Inference engine only:** 7,506 LUTs, 5,183 FFs, 48 BRAM tiles, 73 DSPs. Worst setup / hold slack: +0.174 / +0.075 ns. [Utilization](../../reports/8x8_engine/routed_util.rpt) · [Timing](../../reports/8x8_engine/routed_timing.rpt)
- **Simulated inference:** 66,999,701 cycles (670.00 ms at 100 MHz). [XSim log](../../reports/2026-12-02-full416-inference/run2.log)

Inference latency covers one 416×416 frame from network start to done in RTL simulation.
