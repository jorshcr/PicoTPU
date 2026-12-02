# Project rules
- Target: Tiny YOLOv2 INT8 on Digilent Nexys A7-100T (xc7a100tcsg324-1), DDR2 via MIG.
- Simulator: Verilator 5.x. Every RTL change needs a self-checking testbench that prints PASS or exits with $fatal.
- Run testbenches with hardware/scripts/run_tb.sh (runs from hardware/sim). Keep that convention.
- software/golden/int_ref.py (once it exists) is the source of truth for all numeric results. Hardware must match it exactly.
- After any RTL change, rerun every testbench and paste the PASS lines.
- Never claim something works without showing the test output.
- Testbench outputs (csv, logs, build dirs) are never committed.
- Docs and comments: plain technical language, no em dashes.
- When a task is done: git add, commit with a descriptive message, git push origin dev.

# Code style

## RTL (every .sv file written or edited; read the existing files first and match them)
- Before writing RTL, read TileController.sv, LayerController.sv, ConvEngineTop.sv, SystolicArray.sv and MAC.sv and copy their style.
- File header: `timescale 1ns / 1ps, then a short comment block saying what the module does, its inputs/outputs in plain words, and its timing (like TileController's "Timing: (K + R + C + 7) Clocks per tile").
- Port lists grouped by purpose with short comment headers (e.g. "// Tile Configs, Inputs from LayerController", "// Outputs to LayerController") and the "//-------------------------------------------//" separator where the existing files use it.
- State machines: typedef enum with CAPS state names that say what the state does (IDLE, LOAD_WEIGHT, PREP_TILE, WAIT_TILE, WRITE_TILE, DONE). One always_ff @(posedge clk) with synchronous `if (rst)` and a case statement. Inside each state, a "// data path" section then a "// state transitions" section, exactly like TileController.sv and LayerController.sv.
- Outputs derived from state go in an assign block under "// Output Function Logic Based on States".
- Latched config registers use the _latched suffix (k_latched, rows_latched). Counters use plain names (x_left, y_left, filters_left, rd_addr).
- 4-space indent, begin/end on every multi-line block, snake_case for new signals (keep existing camelCase names in SystolicArray/MAC unchanged).
- Comments explain hardware intent and timing ("one-cycle BRAM read latency, data valid next clock"), not restate the code. One line each, no essays, no banner art, no emojis, no em dashes.
- Readability over cleverness: no nested ternaries more than one level deep, no packed one-line concatenation tricks when separate named registers are clearer (e.g. store a read tag's type, block and index in separate named fields), no generic parameterization or abstraction the design doesn't need, no SystemVerilog interfaces, classes, packages or structs in RTL (testbenches may use queues and classes).
- One state machine per module. If a module passes about 250 lines, split it into smaller modules with clear names rather than growing it.
- Don't reformat or rename anything in existing files beyond what the task requires.

## Python
- Short functions with docstrings that state shapes and units, plain numpy, no frameworks, no type-annotation noise beyond what helps.
