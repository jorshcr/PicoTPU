# 8×16 implementation results

- **Bitstream:** No prebuilt board bitstream is available for this variant.
- **Inference engine only at 100 MHz:** 13,660 LUTs, 9,918 FFs, 80 BRAM tiles, 137 DSPs. Worst setup / hold slack: +0.190 / +0.095 ns. [Utilization](../../reports/8x16_engine/routed_util.rpt) · [Timing](../../reports/8x16_engine/routed_timing.rpt)
- **Simulated inference:** 37,486,852 cycles (374.87 ms at 100 MHz). The full run predates the row-offset register change used for the routed reports. [XSim log](../../reports/2026-12-02-full416-8x16.log) · [Run details](../../reports/2026-12-02-array-latency.md)

Inference latency covers one 416×416 frame from network start to done in RTL simulation.
