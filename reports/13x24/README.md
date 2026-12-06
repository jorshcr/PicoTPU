# 13×24 inference-engine experiment

- **RTL simulation:** 20,407,279 cycles, or **204.07 ms** at 100 MHz. All 15 stages matched the INT8 reference on the fixed 416×416 COCO frame. [Simulation results](simulation.txt)
- **Routed engine only:** 37,161 LUTs (58.6%), 21,906 flip-flops (17.3%), 112 BRAM tiles (83.0%), and 199 DSPs (82.9%) on the XC7A100T. [Utilization](routed_util.rpt)
- **100 MHz setup remains unresolved:** **−0.127 ns** worst setup slack across 12 failing endpoints, with **+0.070 ns** worst hold slack. [Timing summary](timing-summary.txt) · [Worst engine setup path](engine_setup.rpt)

The extra five rows use fabric MACs. The [13×24 RTL](../../hardware/13x24_array/rtl/) contains only files that override the 8×24 sources.

From the repository root with Vivado 2024.1, use the existing software dependencies, INT8 model and COCO fixture `000000005529.jpg` required by the [generator](../../hardware/testbench/gen_full416_8x24.py). Both arrays use the same 24-column weight packing.

```powershell
powershell -ExecutionPolicy Bypass -File hardware/scripts/run_inference_13x24.ps1
vivado -mode batch -source hardware/scripts/route_inference_13x24.tcl -nojournal -nolog
```

The simulation runner prints the temporary output directory. Routing reports go to `hardware/sim/routed_13x24/`.
