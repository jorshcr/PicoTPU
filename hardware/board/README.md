# Board bring-up: synthesis, timing and DDR2 test on the Nexys A7-100T

Scripts in this folder run in Vivado 2024.1 batch mode. They write reports to `reports/` and projects, checkpoints and bitstreams to `build/`. Both folders are gitignored.

| File | What it is |
|---|---|
| `mig/mig_nexys_a7.prj` | MIG settings from Digilent's Nexys A7-100T board files (source and the three changes are in the comment at its top) |
| `create_mig.tcl` | Creates the MIG IP `mig_ddr2` from the .prj and generates it |
| `synth_core.tcl` | Out-of-context synthesis, place and route of `InferenceCore` at 81.25 MHz |
| `build_mig_test.tcl` | Full build of the DDR2 test design `mig_test_top` to a bitstream |
| `program_board.tcl` | Programs the board over USB-JTAG (`-tclargs <bit>` for another bitstream) |
| `build_uart_test.tcl` | Full build of the USB-UART to DDR2 link design `uart_test_top` |
| `uart_test/` | UART link test RTL and `uart_test.xdc` (bridge simulated by `hardware/testbench/UartDdrBridge_tb.sv`) |
| `mig_test/` | DDR2 test RTL and `mig_test.xdc` (simulated by `hardware/testbench/MigTestCore_tb.sv`) |

## Steps, in order

1. **Vivado version:** 2024.1, any edition that includes Artix-7 (the free Standard edition does). You do not need Digilent's board files, because the scripts use the part number and the .prj.

2. **Open a shell in this folder** with Vivado on the PATH:
   ```
   cd hardware/board
   source <Vivado install>/2024.1/settings64.sh     # Linux; on Windows use the Vivado 2024.1 Tcl shell
   ```

3. **Generate the MIG IP on its own** (about 2 minutes). This checks the .prj before the long build:
   ```
   vivado -mode batch -source create_mig.tcl -log reports/create_mig.log -journal reports/create_mig.jou
   ```
   It writes `reports/mig_ddr2.veo` (the generated port list) and `reports/mig_params.txt`.

4. **Synthesize the accelerator core** (about 15 to 40 minutes):
   ```
   vivado -mode batch -source synth_core.tcl -log reports/synth_core.log -journal reports/synth_core.jou
   ```
   The last line of the log prints the routed WNS.

5. **Build the DDR2 test bitstream** (about 15 to 30 minutes):
   ```
   vivado -mode batch -source build_mig_test.tcl -log reports/build_mig_test.log -journal reports/build_mig_test.jou
   ```
   The bitstream lands in `hardware/board/build/mig_test_top.bit`. The run's copy is in `build/mig_test/mig_test.runs/impl_1/`.

6. **Program the board:**
   - Connect the USB cable to the PROG/UART port and set the power switch to ON.
   - Put jumper JP1 on JTAG.
   - Then run:
   ```
   vivado -mode batch -source program_board.tcl -log reports/program.log -journal reports/program.jou
   ```
   (Alternatively, Hardware Manager GUI: Open Target, Auto Connect, Program Device, then select `build/mig_test_top.bit`.)

7. **Check the board.** On success:
   - **LED0:** on within a second of programming (MIG calibration done).
   - **LED3:** blinks steadily, about 1.65 s per on-off cycle (heartbeat on ui_clk).
   - **7-segment, left four digits:** pass count in hex, counting up by a few passes per second. Each pass writes and reads 16 MB and does 1024 read-after-write checks.
   - **7-segment, right four digits:** error count in hex, which stays `0000`.
   - **LED1:** on after the first pass, and stays on while there are no errors.
   - **LED2:** off. It turns on at the first mismatch and stays on.
   - **BTNC:** pressing it for longer than 13 ms resets both counts to `0000`, and the test restarts.
   - **CPU RESET:** resets the clocks and the MIG. LED0 goes off and comes back after recalibration.

   If LED0 never lights, calibration failed. If LED2 lights, note the error count shown.

## What to paste back

- **MIG generation:**
  - `reports/mig_params.txt` (whole file).
  - The module port list from `reports/mig_ddr2.veo`.
  - Any CRITICAL WARNING or ERROR lines from `reports/create_mig.log`.
- **Core:**
  - From `reports/core_utilization_synth.txt` and `reports/core_utilization_routed.txt`: the Slice LUTs, Slice Registers, Block RAM Tile, RAMB36/FIFO, RAMB18 and DSPs rows.
  - From `reports/core_utilization_hier_routed.txt`: the rows for `conv`, `pool`, `controller` and `arbiter`.
  - From `reports/core_timing_routed.txt`: the Design Timing Summary block (WNS, TNS, WHS, THS and the failing endpoint counts).
  - From `reports/core_worst10_routed.txt`: for each of the 10 paths, the startpoint, endpoint, slack, data path delay, logic levels and logic/route split. Also paste the full text of the worst path.
  - If the routed run fails, paste the same items from the `_synth` reports.
- **MIG test build:**
  - `reports/mig_test_clock_slack.txt` (whole file, with ui_clk marked).
  - The Design Timing Summary block from `reports/mig_test_timing_summary.txt`.
  - The Slice LUTs, Slice Registers, Block RAM Tile, DSPs, Bonded IOB, MMCME2_ADV and PLLE2_ADV rows from `reports/mig_test_utilization.txt`.
  - Any CRITICAL WARNING or ERROR lines from `reports/build_mig_test.log`.
- **Board:** the LED states, and the two 7-segment numbers after about 10 seconds.

## Notes

- The MIG instance in `mig_test_top.sv` connects only the ports every DDR2 native configuration has. Request inputs it leaves out (`app_sr_req`, `app_ref_req`, `app_zq_req`) tie to 0, and status outputs are not used. If elaboration reports a port mismatch, paste `reports/mig_ddr2.veo`.
- `synth_core.tcl` constrains only the core clock. The core's memory port goes to MemPort64ToMig inside the FPGA, so its I/O paths show as unconstrained in the out-of-context reports. That is expected.

## USB-UART to DDR2 link (uart_test_top)

This design puts `UartDdrBridge` on the USB-UART at 3 Mbaud, using MemArbiter port 2, MemPort64ToMig and the same MIG IP. On the PC side, `software/host/fpga_link.py` writes and reads DDR. The protocol is described in the docstrings of `UartDdrBridge.sv` and `fpga_link.py`.

1. **Build** (about 15 to 30 minutes):
   ```
   cd hardware/board
   vivado -mode batch -source build_uart_test.tcl -log reports/build_uart_test.log -journal reports/build_uart_test.jou
   ```
   The bitstream lands in `hardware/board/build/uart_test_top.bit`. If 3 Mbaud turns out unreliable, rebuild with `UART_CLKS_PER_BIT=88` set in the environment (921600 baud), and pass `--baud 921600` to every `fpga_link.py` command.

2. **Program the board** (same JTAG setup as above):
   ```
   vivado -mode batch -source program_board.tcl -tclargs build/uart_test_top.bit -log reports/program.log -journal reports/program.jou
   ```
   LED0 should turn on within a second (MIG calibration done).

3. **Find the serial port.** The single USB cable carries both JTAG and the UART. The UART is the second FTDI interface:
   - Linux: usually `/dev/ttyUSB1`.
   - macOS: the `/dev/cu.usbserial-...1` entry (the name ends in 1).
   - Windows: the higher of the two COM numbers.

   Close any terminal program using the port. For full speed, set the FTDI latency timer to 1 ms:
   - Linux: `echo 1 | sudo tee /sys/bus/usb-serial/devices/ttyUSB1/latency_timer`.
   - Windows: Device Manager, the port's Properties, Advanced, Latency Timer = 1.

   The default of 16 ms adds about 15 ms per frame.

4. **Set up Python** (once): `cd software && python -m venv .venv && .venv/bin/pip install -r requirements.txt`. This includes pyserial.

5. **Run, from `software/`, replacing PORT:**
   ```
   .venv/bin/python host/fpga_link.py --port PORT ping
   .venv/bin/python host/fpga_link.py --port PORT status
   .venv/bin/python host/fpga_link.py --port PORT memtest --mbytes 16
   .venv/bin/python host/fpga_link.py --port PORT upload models/tiny-yolov2-int8/model_256.bin
   ```
   - `ping` prints `PING ok: YOLO version 1`.
   - `status` prints `0x01` with `calib_done: True`.
   - `memtest` writes 16 MB of random data from word 0, reads it back and prints `0 mismatched words`. Expect about 60 s to write and 56 s to read.
   - `upload` writes the model to its mapped address (word 0x54000), reading every 4 KB block back and comparing CRC32. It prints an expected time of 80.8 s at 3 Mbaud with a 1 ms latency timer, then the measured time. `model_256.bin` is generated by `software/golden/export_ddr.py`.

   Without hardware, the same commands run against a Python model of the bridge with `--loopback-sim` instead of `--port`. The tests are in `software/host/test_fpga_link.py`.

6. **Check the board:**
   - **LED0:** on (calibration done).
   - **LED1:** flickers while the PC sends.
   - **LED2:** flickers while the FPGA answers.
   - **LED3:** on only if the last response was a NAK, so it should be off.
   - **7-segment, right four digits:** frames received, in hex.
   - **7-segment, left four digits:** partial frames dropped, which should stay `0000`.

7. **What to paste back:**
   - The output of `ping`, `status`, `memtest` (both times and the mismatch count) and `upload` (the expected and measured lines).
   - The 7-segment numbers afterwards, and LED3.
   - `reports/uart_test_clock_slack.txt`.
   - The Slice LUTs, Slice Registers, Block RAM Tile and DSPs rows of `reports/uart_test_utilization.txt`.
   - Any CRITICAL WARNING or ERROR lines from `reports/build_uart_test.log`.
   - If a command fails: its full output, plus whether LED3 was on and whether the left display digits moved.
