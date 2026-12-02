# Experimental RTL (not built)

Nothing here is part of a Vivado build: the build scripts read only `hardware/rtl`, `hardware/board` and their `.mem` files. Each group's testbenches do run in the regression (`hardware/scripts/run_tb.sh`), compiled with the group's own files in place of the same-named `hardware/rtl` files.

## planar_engine/: the partner's planar inference engine (master, commits f47d1c1 and d3cd110)

A second complete inference engine: `inference_top` (NetworkController plus `ConvLayerSystem` and a planar `PoolEngine`), with `LayerController`, `TransferEngine`, `MIG_read`, `MIG_write` and `WindowRowLoader` feeding `LineBuffer`/`SpatialWindowGen` (from `hardware/rtl`). It is bit-exact against `int_ref` (the 416 run in `reports/2026-12-02-full416-inference`, and the same harness at 256). It is kept out of the build because it conflicts with the recorded design decisions (`ARCHITECTURE.md`, "Design decisions"):

- **Feature-map layout and memory map:** planar CHW with rows padded to 16 bytes and its own byte bases (maps at 0x1000000 and 0x1400000, biases at 0x1900000, weights at 0x2000000), not the int_ref layout and the `export_ddr.py` memory map. Its layer tables are `planar_network_256.mem` and `planar_network_416.mem`.
- **Clocks:** the conv path runs on a separate `engine_clk`, with the data crossing from `ui_clk` in `MIG_read`.
- **DDR access:** it drives the MIG user interface directly (conv and pool take turns on the native port), not through `MemArbiter` and `MemPort64ToMig`, so the UART bridge and the camera cannot share the memory.
- **Vivado-only macro:** `MIG_read.sv` instantiates `xpm_fifo_async`. `sim_models/xpm_fifo_async.sv` is a behavioural stand-in used only so its testbenches run under Verilator.
- **Same names as build modules:** `LayerController.sv`, `TransferEngine.sv` and `PoolEngine.sv` are its own versions, different modules from the ones in `hardware/rtl`.

The weight k-order is the agreed (c, ky, kx) one (it uses `int_ref.pack_weights`), and the numerics are int_ref's.

Throughput, for the discussion: on the real 256 x 256 network the planar engine needs 24.3 M engine clocks against 53.0 M ui_clk clocks for `InferenceCore` (`InferenceCore_real_tb`). The two runs use different memory models, so this is not a like-for-like comparison. The planar harness answers every read the next clock and stalls on 1 clock in 5; `MigUiModel` adds an 8 to 20 clock read latency and stalls 25% of clocks at random.

Testbenches (`planar_engine/testbench`, run by `run_tb.sh`): `LayerMapAddress`, `LayerPrefetch`, `MIG_write`, `TransferEngineRead`, `NetworkSystem` (3-step planar network), `ConvLayerSystem` (renamed from master's `system_top_tb`, so it is not confused with the board's `system_top`).
