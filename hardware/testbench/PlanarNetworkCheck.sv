`timescale 1ns/1ps
// PlanarNetworkCheck: testbench body (not a testbench itself) for PlanarNetwork256_tb and
// PlanarNetwork416_tb. Runs the real Tiny YOLOv2 at SIZE on inference_top with the board's own
// layer table (rtl/planar_network_<SIZE>.mem), DDR loaded as on PicoTPU_Top: the model image
// from software/golden/planar.py and the camera-prepared input at MAP_A. Checks every step's
// planar output against int_ref, byte for byte, as each step finishes.
// Data: software/golden/gen_planar_tests.py --size SIZE (testbench/data/planar_<SIZE>, not
// committed); prints SKIP without it. DDR model: next-clock reads, app_rdy low 1 clock in 5,
// app_wdf_rdy low 1 in 3. engine clk 100 MHz, ui_clk 81.25 MHz.
module PlanarNetworkCheck #(parameter int SIZE = 256);
    localparam string DATA = $sformatf("../testbench/data/planar_%0d/", SIZE);
    bit clk, ui_clk, rst = 1, ui_rst = 1, net_start;
    always #5 clk = !clk;
    always #6.154 ui_clk = !ui_clk;

    wire net_done, net_error, step_done;
    wire [4:0] error_step, step_index;
    wire app_en, app_wdf_wren, app_wdf_end;
    wire [2:0] app_cmd;
    wire [26:0] app_addr;
    wire [127:0] app_wdf_data;
    wire [15:0] app_wdf_mask;
    bit [127:0] app_rd_data;
    bit app_rd_data_valid;
    int tick = 0, cycles = 0;
    wire app_rdy = tick % 5 != 0, app_wdf_rdy = tick % 3 != 0;

    inference_top #(.TABLE_FILE($sformatf("../rtl/planar_network_%0d.mem", SIZE))) dut (.init_calib_complete(1'b1), .*);

    // DDR: 64 MB of 128-bit MIG words; app_addr counts 16-bit units
    bit [127:0] mem [0:(1 << 22) - 1];
    bit [143:0] writes [$], beat;
    int index;
    always @(posedge ui_clk) begin
        tick <= tick + 1;
        app_rd_data_valid <= 0;
        if (app_wdf_wren && app_wdf_rdy) writes.push_back({app_wdf_mask, app_wdf_data});
        if (app_en && app_rdy) begin
            index = app_addr >> 3;
            if ($isunknown(app_addr) || index >= (1 << 22)) $fatal(1, "bad app_addr %h", app_addr);
            if (app_cmd == 1) begin
                app_rd_data <= mem[index];
                app_rd_data_valid <= 1;
            end else begin
                if (writes.size() == 0) $fatal(1, "write command without data");
                beat = writes.pop_front();
                for (int j = 0; j < 16; j++) if (!beat[128 + j]) mem[index][8*j +: 8] = beat[8*j +: 8];
            end
        end
    end

    int steps_file, step_file, h, w, c, base, got, byte_index, step = 0, bad = 0;
    byte unsigned gold [0:4194303];
    initial begin
        steps_file = $fopen({DATA, "steps.txt"}, "r");
        if (steps_file == 0) begin
            $display("SKIP: no %ssteps.txt (run software/golden/gen_planar_tests.py)", DATA);
            $finish;
        end
        $readmemh({DATA, "ddr.hex"}, mem);
        repeat (20) @(negedge clk);
        rst = 0; ui_rst = 0;
        @(negedge clk); net_start = 1;
        @(negedge clk); net_start = 0;
        while (!net_done) begin
            @(negedge clk);
            cycles++;
            if (cycles > 400_000_000) $fatal(1, "timeout in step %0d", step);
            if (step_done) begin
                if (step_index != step || $fscanf(steps_file, "%d %d %d %d", base, h, w, c) != 4)
                    $fatal(1, "step order: got step %0d, expected %0d", step_index, step);
                step_file = $fopen($sformatf("%sstep%0d.bin", DATA, step), "rb");
                got = $fread(gold, step_file);
                $fclose(step_file);
                if (got != h * w * c) $fatal(1, "step %0d: %0d reference bytes", step, got);
                for (int ch = 0; ch < c; ch++) for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) begin
                    byte_index = base + (ch * h + y) * ((w + 15) / 16 * 16) + x;
                    if (mem[byte_index >> 4][8 * (byte_index % 16) +: 8] !== gold[(ch * h + y) * w + x])
                        $fatal(1, "step %0d c %0d y %0d x %0d: rtl %0d, int_ref %0d", step, ch, y, x,
                               $signed(mem[byte_index >> 4][8 * (byte_index % 16) +: 8]),
                               $signed(gold[(ch * h + y) * w + x]));
                end
                $display("step %0d ok at %0d engine clocks", step, cycles);
                step++;
            end
        end
        if (net_error || step != 15) $fatal(1, "network error %0d after %0d steps", net_error, step);
        $display("PASS: real network at %0d on planar_network_%0d.mem matches int_ref at all 15 steps, %0d engine clocks", SIZE, SIZE, cycles);
        $finish;
    end
endmodule
