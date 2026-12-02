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
| `build_camera_test.tcl` | Full build of the OV7670 camera test design `camera_test_top` |
| `camera_test/` | Camera test RTL and `camera_test.xdc` (blocks simulated by `Ov7670Capture_tb`, `FramePrep_tb`, `Ov7670Sccb_tb`) |
| `mig_test/` | DDR2 test RTL and `mig_test.xdc` (simulated by `hardware/testbench/MigTestCore_tb.sv`) |
| `build_system.tcl` | Full build of the complete demo `system_top` (camera, FramePrep, InferenceCore, UART) |
| `system/` | Demo RTL (`system_top`, `SystemCore`) and `system.xdc` (`SystemCore` simulated by `hardware/testbench/SystemCore_tb.sv`) |

## Bring-up order

Bring the board up one design at a time; each one adds a block to the last, so a failure points to the new block. All are built from `hardware/board` with `vivado -mode batch -source <script>` and programmed with `program_board.tcl -tclargs build/<name>_top.bit`.

1. **mig_test** (`build_mig_test.tcl`, section "Steps, in order" below). Passing: LED0 on (DDR2 calibrated), the left display digits count passes, the right digits stay `0000`, LED2 stays off.
2. **uart_test** (`build_uart_test.tcl`, section "USB-UART to DDR2 link"). Passing: `fpga_link.py ping` prints `PING ok: YOLO version 1`, `memtest --mbytes 16` prints `0 mismatched words`, and `upload` of `model_256.bin` finishes with every block verified.
3. **camera_test** (`build_camera_test.tcl`, section "OV7670 camera to DDR2"). Passing: LED0 and LED1 on, BTNC lights LED2, BTNU lights LED3, LED4 stays off, and `show_frame.py` saves a picture that looks right (colors, orientation) and prints `0 of 24576 words differ (bit-exact)`.
4. **system** (`build_system.tcl`, section "Full demo" at the end). Passing: `demo.py upload` ends with `STATUS 0x42: READY; model loaded`, `demo.py run --check` prints the detections, about 650 ms of inference time and `MATCH`, and the right display digits show about `0652` (652 ms is the simulated time at 81.25 MHz).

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

## OV7670 camera to DDR2 (camera_test_top)

This design configures the OV7670 over SCCB, captures one 640 x 480 RGB565 frame into DDR, and converts it into the network's 256 x 256 x 3 int8 input with `FramePrep`. The UART bridge from the previous section stays in, so the PC can read both results.

1. **Check the camera wiring first.** The pin mapping below is an assumption: compare it with the physical wiring before building. If it differs, edit only the `PACKAGE_PIN` values in `camera_test/camera_test.xdc`, whose marked block at the top shows the same table.

   **ASSUMED OV7670 WIRING, TO BE CONFIRMED:**

   | Pmod pin | FPGA pin | Camera signal | Pmod pin | FPGA pin | Camera signal |
   |---|---|---|---|---|---|
   | JA1 | C17 | D0 | JA7 | D17 | D4 |
   | JA2 | D18 | D1 | JA8 | E17 | D5 |
   | JA3 | E18 | D2 | JA9 | F18 | D6 |
   | JA4 | G17 | D3 | JA10 | G18 | D7 |
   | JB1 | D14 | PCLK | JB7 | E16 | SIOC |
   | JB2 | F16 | HREF | JB8 | F13 | SIOD |
   | JB3 | G16 | VSYNC | JB9 | G13 | RESET (driven high) |
   | JB4 | H14 | XCLK (24 MHz out) | JB10 | H16 | PWDN (driven low) |

   - Camera 3.3 V and GND go to Pmod pins 6/12 and 5/11.
   - PCLK on JB1 is not a clock-capable pin, so the XDC sets `CLOCK_DEDICATED_ROUTE FALSE` for it. If you can move PCLK to JB3 or JB10 (MRCC pins), that line can go.

2. **Build** (about 15 to 30 minutes):
   ```
   cd hardware/board
   vivado -mode batch -source build_camera_test.tcl -log reports/build_camera_test.log -journal reports/build_camera_test.jou
   ```
   The bitstream lands in `hardware/board/build/camera_test_top.bit`.

3. **Program the board** (same JTAG setup as above):
   ```
   vivado -mode batch -source program_board.tcl -tclargs build/camera_test_top.bit -log reports/program.log -journal reports/program.jou
   ```

4. **Check the LEDs after programming:**
   - **LED0:** on within a second (MIG calibration done).
   - **LED1:** on about 0.1 s later (all 169 SCCB register writes sent).

5. **Capture and prepare:**
   - Press **BTNC** to capture a frame. **LED2** lights when it is in DDR, and the left four display digits count captures.
   - Press **BTNU** to run FramePrep. **LED3** lights when the 256 x 256 input is written.
   - **LED4** means a capture error: the FIFO overflowed, or the frame was short.
   - `--capture` in the next step sends START over the UART, which captures like BTNC. FramePrep still needs BTNU.

6. **Read both images back**, from `software/`, replacing PORT:
   ```
   .venv/bin/python host/show_frame.py --port PORT --out camera_out
   ```
   This writes `camera_out/frame.png` (640 x 480, as captured) and `camera_out/prepped.png` (256 x 256, the network input). It also recomputes `int_ref.frame_prep` from the frame it read and prints how many of the 24576 input words differ; it should say `0 of 24576 words differ (bit-exact)`. The first line printed is the STATUS byte with its five flags.

7. **What to paste back:**
   - Whether the wiring table matched, or what you changed.
   - The LED states after programming, after BTNC and after BTNU.
   - The full output of `show_frame.py`, and the two PNGs (or a description of them: correct colors, upright, not mirrored).
   - `reports/camera_test_clock_slack.txt` (whole file; `cam_pclk` should appear with positive slack).
   - The Slice LUTs, Slice Registers, Block RAM Tile, DSPs, Bonded IOB and MMCME2_ADV rows of `reports/camera_test_utilization.txt`.
   - Any CRITICAL WARNING or ERROR lines from `reports/build_camera_test.log`.
   - If the image looks wrong: whether the colors are swapped (red and blue), shifted, or the picture is noise. These point to different causes: the RGB565 byte order, the data pins, or PCLK.

## Full demo (system_top)

`system_top` runs the whole demo: the camera frame goes through `FramePrep` into `InferenceCore`, and `software/host/demo.py` uploads the model and shows the detections. It uses the camera wiring from the previous section (the same pin block, marked to confirm, is at the top of `system/system.xdc`).

1. **Build** (about 20 to 40 minutes):
   ```
   cd hardware/board
   vivado -mode batch -source build_system.tcl -log reports/build_system.log -journal reports/build_system.jou
   ```
   The bitstream lands in `build/system_top.bit`. The reports, all after routing, are `reports/system_utilization.txt`, `system_timing_summary.txt`, `system_worst_paths.txt` (10 worst setup paths), `system_clocks.txt` and `system_clock_slack.txt` (WNS and TNS per clock).

2. **Program:**
   ```
   vivado -mode batch -source program_board.tcl -tclargs build/system_top.bit -log reports/program.log -journal reports/program.jou
   ```
   LED0 lights within a second (DDR2 calibrated). The left display digits go from `0000` to `0001` about 0.1 s later: the camera is configured and the board waits for the model.

3. **Upload the model**, from `software/`, replacing PORT:
   ```
   .venv/bin/python host/demo.py --port PORT upload
   ```
   This sends `models/tiny-yolov2-int8/model_256.bin` (11.3 MB) with every 4 KB block read back and checked, about 81 s at 3 Mbaud (`--fast` skips the read-back, about 40 s), then sends MODEL_LOADED. It ends with `STATUS 0x42: READY; model loaded`; LED1 lights and the display shows state `0002`. After CPU_RESET or reprogramming, upload again: the controller forgets MODEL_LOADED, and DDR2 contents are not guaranteed across a MIG reset.

4. **Capture and run**, either way:
   - **Buttons:** BTNC captures a frame and prepares it (LED2 lights), a second BTNC runs the network. BTNU does both in one press. Then read the result with `demo.py --port PORT run --button`, started before the press.
   - **PC:** `.venv/bin/python host/demo.py --port PORT run --check` sends CAPTURE, waits for the prepared frame, sends RUN and polls STATUS until done.

   `run` reads back the frame and the 8 x 8 x 425 output, decodes them with `quantize_int8.py`'s region decoder and NMS, prints each detection and the inference time measured from the PC, and saves `demo_out/frame.npy`, `output.npy`, `frame.png` and `detections.png` (boxes and COCO labels), then shows the picture (`--no-show` to skip). `--check` also runs the offline check below.

5. **Offline check:** `.venv/bin/python host/demo.py offline` runs `int_ref.run_network` on `demo_out/frame.npy` and compares the result with `demo_out/output.npy` byte for byte. It prints `MATCH`, or the number of differing bytes and the first mismatching index (y, x, channel) with both values.

**LEDs and display:**

| | Meaning |
|---|---|
| LED0 | DDR2 calibration done |
| LED1 | model loaded (MODEL_LOADED received) |
| LED2 | a captured and prepared frame is waiting to run |
| LED3 | the network is running |
| LED4 | the last run finished without error |
| LED5 | error: capture error or network error (STATUS gives which) |
| Left 4 digits | controller state: 0 INIT, 1 WAIT_MODEL, 2 READY, 3 START_CAPTURE, 4 WAIT_CAPTURE, 5 START_PREP, 6 WAIT_PREP, 7 CAPTURED, 8 START_RUN, 9 WAIT_RUN, A DONE |
| Right 4 digits | last inference time in milliseconds (decimal, counted in ui_clk cycles; it counts up during a run) |

The STATUS byte (`fpga_link.py --port PORT status`, or the first line `demo.py` prints) is: bits 3:0 the state code, or the error step while bit 5 is set; bit 4 last run done; bit 5 error; bit 6 model loaded; bit 7 frame ready. Error step 0 to 14 is the network step that failed, 15 a capture error.

**Troubleshooting:**
- **Calibration never completes (LED0 stays off):** the DDR2 or its clocks. Press CPU_RESET; if it still fails, go back to mig_test, which has to pass first.
- **SCCB never done (LED0 on, display stuck at `0000`):** the SCCB master only sends; it does not wait for the camera to acknowledge, so it finishes about 70 ms after calibration whether a camera is connected or not. A display stuck at `0000` therefore means the design itself is not running: check that `system_top.bit` was programmed, and look for CRITICAL WARNINGs in `reports/build_system.log`. A camera that ignored its configuration shows up later, as a capture that never finishes or a wrong picture.
- **Capture never finishes (display stuck at `0004`):** no VSYNC or PCLK from the camera. Check XCLK (24 MHz on the XCLK pin), the power, RESET (high), PWDN (low) and the PCLK and VSYNC wiring against the pin table; camera_test should pass first.
- **Capture error (LED5, STATUS error step 15):** the FIFO overflowed or a frame ended early (VSYNC during the frame). A short frame usually means a noisy PCLK or VSYNC: check the wiring and ground. Run camera_test and `show_frame.py` to look at the frame itself.
- **Network error (LED5, STATUS error step 0 to 14):** that step's engine rejected its layer table row. The table is built into the bitstream from `hardware/rtl/layer_table_256.mem`, so rebuild after any change to the model export (`software/golden/export_ddr.py`), and paste the step number.
- **Output mismatch (`demo.py offline` prints MISMATCH):**
  1. Upload again without `--fast`, so every block is read back.
  2. Check the frame preparation alone: `fpga_link.py --port PORT start --mode 2` captures and prepares without running, then `show_frame.py --port PORT` compares the input map with `int_ref.frame_prep` (after a run the input map has been overwritten by later steps). `show_frame.py` decodes the STATUS byte with camera_test's bits, so ignore its first line here.
  3. If both are fine, paste the MISMATCH line and the frame (`demo_out/frame.npy`).

**What to paste back:**
- The full output of `demo.py upload` and `demo.py run --check`, and `detections.png`.
- The display's right digits after a run.
- `reports/system_clock_slack.txt` (whole file), the first path of `reports/system_worst_paths.txt`, and the Slice LUTs, Slice Registers, Block RAM Tile, DSPs and Bonded IOB rows of `reports/system_utilization.txt`.
- Any CRITICAL WARNING or ERROR lines from `reports/build_system.log`.
