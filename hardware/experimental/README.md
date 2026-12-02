# Experimental RTL (not built, not simulated)

`MIG_read.sv` and `MIG_write.sv` come from master (commit cf58a7f). They are kept here for reference only.

- They drive the MIG user interface directly. The design instead reaches the MIG only through `MemArbiter` and `MemPort64ToMig`.
- They assume a separate engine clock. The design runs on one clock, the MIG `ui_clk`.
- They address the planar feature-map layout, which was not adopted. See "Design decisions" in `ARCHITECTURE.md`.
- `MIG_read.sv` instantiates `xpm_fifo_async`, a Vivado-only macro, so Verilator cannot compile it.

Neither file is part of the build scripts or the regression: `hardware/scripts/run_tb.sh` compiles only `hardware/rtl/*.sv`. Neither has a testbench.
