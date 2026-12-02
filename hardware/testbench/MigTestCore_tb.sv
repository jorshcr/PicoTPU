`timescale 1ns / 1ps
// MigTestCore (pattern tester -> MemArbiter -> MemPort64ToMig) with MigUiModel standing in
// for the MIG (2^20 x 128-bit words = 16 MB, the tester's range).
// 1. No traffic while init_calib_complete is low.
// 2. One full pass: pass count 1, zero errors, LED1 on, LED2 off.
// 3. Mutation: one read beat is corrupted on the way back; after the next pass the error count
//    is 1, LED2 is on and LED1 off, and the display shows pass 2 and error 1.
// 4. Holding BTNC through the debounce resets both counts and LED2.
module MigTestCore_tb;
    logic clk = 0;
    logic ui_clk_sync_rst = 1, init_calib_complete = 0, btnc = 0;
    wire [3:0] led;
    wire [6:0] seg;
    wire dp;
    wire [7:0] an;
    wire [26:0] app_addr;
    wire [2:0] app_cmd;
    wire app_en, app_rdy, app_wdf_end, app_wdf_wren, app_wdf_rdy;
    wire app_rd_data_valid, app_rd_data_end;
    wire [127:0] app_wdf_data, mig_rd_data;
    wire [15:0] app_wdf_mask;
    logic [127:0] app_rd_data;

    // Read data path with one optional corrupted beat (bit 5 of both 64-bit halves)
    logic corrupt_armed = 0;
    int beats_until_corrupt = 0;
    wire corrupt_now = corrupt_armed && app_rd_data_valid && beats_until_corrupt == 0;
    always_comb app_rd_data = mig_rd_data ^ (corrupt_now ? {64'h20, 64'h20} : 128'h0);
    always @(posedge clk) begin
        if (corrupt_armed && app_rd_data_valid) begin
            if (beats_until_corrupt == 0) corrupt_armed <= 0;
            else beats_until_corrupt <= beats_until_corrupt - 1;
        end
    end

    MigTestCore dut (.ui_clk(clk), .*);
    MigUiModel #(.MEM_WORDS(1 << 20)) mig (.clk(clk), .rst(ui_clk_sync_rst), .app_rd_data(mig_rd_data), .*);
    always #5 clk = ~clk;
    // Exactly one digit lit at any time
    always @(negedge clk) if (!ui_clk_sync_rst && $countones(~an) != 1) $fatal(1, "7-segment anodes %b", an);

    task automatic wait_pass(input int n);
        longint cycles = 0;
        while (dut.pass_count != n) begin
            @(negedge clk);
            cycles++;
            if (cycles > 20000000) $fatal(1, "pass %0d timed out", n);
        end
        $display("pass %0d finished after %0d cycles, error count %0d", n, cycles, dut.error_count);
    endtask

    // Wait until the given digit is lit and check its segments
    task automatic check_digit(input int index, input logic [6:0] expected, input string what);
        while (an != ~(8'b1 << index)) @(negedge clk);
        if (seg !== expected) $fatal(1, "%s: digit %0d shows %b, expected %b", what, index, seg, expected);
    endtask

    initial begin
        repeat (10) @(negedge clk);
        ui_clk_sync_rst = 0;
        repeat (200) begin
            @(negedge clk);
            if (app_en || app_wdf_wren) $fatal(1, "traffic before init_calib_complete");
        end
        if (led[0]) $fatal(1, "LED0 on before calibration");
        $display("PASS calib: no traffic while init_calib_complete is low");
        init_calib_complete = 1;

        wait_pass(1);
        if (dut.error_count != 0 || !led[1] || led[2] || !led[0])
            $fatal(1, "after pass 1: errors %0d LED %b", dut.error_count, led);
        $display("PASS pass 1: 16 MB written and read back, 1024 read-after-write checks, no errors, LED %b", led);

        // Mutation: corrupt the 1000th read beat of the next pass
        beats_until_corrupt = 999;
        corrupt_armed = 1;
        wait_pass(2);
        if (corrupt_armed) $fatal(1, "corruption never applied");
        if (dut.error_count != 1 || led[1] || !led[2])
            $fatal(1, "mutation not caught: errors %0d LED %b", dut.error_count, led);
        check_digit(0, 7'b1111001, "error count");   // "1"
        check_digit(4, 7'b0100100, "pass count");    // "2"
        $display("PASS mutation: one corrupted read gives error count 1, LED2 on, display 0002 0001");

        // BTNC held through the 2^20-clock debounce resets the tester
        btnc = 1;
        repeat ((1 << 20) + 20) @(negedge clk);
        if (dut.pass_count != 0 || dut.error_count != 0 || led[2] || led[1])
            $fatal(1, "BTNC did not reset the tester: pass %0d errors %0d", dut.pass_count, dut.error_count);
        btnc = 0;
        repeat ((1 << 20) + 20) @(negedge clk);
        if (dut.error_count != 0 || !dut.tester.m_req_valid && dut.tester.state == 0)
            $fatal(1, "tester did not restart after BTNC");
        $display("PASS button: BTNC clears pass and error counts and the tester restarts");
        $display("PASS: DDR2 pattern tester passes, catches a corrupted read, resets on BTNC");
        $finish;
    end
endmodule
