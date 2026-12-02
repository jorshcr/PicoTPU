`timescale 1ns / 1ps
// Ov7670Sccb with the real table (hardware/rtl/ov7670_rgb565_vga.mem) and short timing
// parameters. A bus decoder sees SIO_D as siod_out when siod_oe is set, else high (pull-up), and
// checks the SCCB waveform:
// - start = SIO_D falling while SIO_C is high, stop = SIO_D rising while SIO_C is high, and no
//   other SIO_D change while SIO_C is high;
// - each write is start, 27 bits sampled on SIO_C rising edges, stop: ID 0x42, register, value,
//   each byte followed by a don't-care bit with SIO_D released, data bits driven; the stop's own
//   SIO_C rising edge (SIO_D low) is a 28th edge;
// - SIO_C high and low times at least 2 quarter periods, SIO_D stable at least a quarter period
//   before each SIO_C rising edge and after each falling edge, start/stop setup at least a quarter;
// - the first start at least STARTUP_CLKS after reset, bus free at least 4 quarters between
//   writes and at least RESET_WAIT_CLKS after the COM7 soft reset write;
// - every table entry is written once, in order, then done with entries_sent = table length.
module Ov7670Sccb_tb;
    localparam int QUARTER = 5;
    localparam int STARTUP = 100;
    localparam int RESET_WAIT = 3000;
    localparam string TABLE = "../rtl/ov7670_rgb565_vga.mem";

    logic clk = 0, rst = 1;
    wire done, sioc, siod_out, siod_oe;
    wire [7:0] entries_sent;

    Ov7670Sccb #(.TABLE_FILE(TABLE), .QUARTER_CLKS(QUARTER), .STARTUP_CLKS(STARTUP),
                 .RESET_WAIT_CLKS(RESET_WAIT)) dut (.*);
    always #5 clk = ~clk;

    logic [15:0] table_rom [0:255];
    int table_len;

    wire siod = siod_oe ? siod_out : 1'b1;
    logic sioc_prev = 1, siod_prev = 1;
    int cycle = 0, last_sioc_rise = 0, last_sioc_fall = 0, last_siod_change = 0;
    int last_stop = 0, reset_released = 0;
    int writes_seen = 0, bits_seen = 0;
    logic in_write = 0, previous_was_reset = 0;
    logic [26:0] bits;
    logic [26:0] driven;

    always @(posedge clk) begin
        cycle <= cycle + 1;
        sioc_prev <= sioc;
        siod_prev <= siod;
        if (!rst) begin
            // SIO_D edges while SIO_C is high are start or stop
            if (sioc && sioc_prev && siod != siod_prev) begin
                if (cycle - last_sioc_rise < QUARTER) $fatal(1, "FAIL: start/stop setup too short");
                if (!siod) begin
                    if (in_write) $fatal(1, "FAIL: start inside a write");
                    if (writes_seen == 0 && cycle - reset_released < STARTUP)
                        $fatal(1, "FAIL: first start %0d clocks after reset", cycle - reset_released);
                    if (writes_seen != 0 && cycle - last_stop < 4 * QUARTER)
                        $fatal(1, "FAIL: bus free time %0d clocks", cycle - last_stop);
                    if (previous_was_reset && cycle - last_stop < RESET_WAIT)
                        $fatal(1, "FAIL: only %0d clocks after the soft reset", cycle - last_stop);
                    in_write <= 1;
                    bits_seen <= 0;
                end else begin
                    check_write();
                    in_write <= 0;
                    last_stop <= cycle;
                end
            end
            if (!sioc && siod != siod_prev && in_write && cycle - last_sioc_fall < QUARTER)
                $fatal(1, "FAIL: SIO_D changed %0d clocks after SIO_C fell", cycle - last_sioc_fall);
            if (siod != siod_prev) last_siod_change <= cycle;
            if (sioc && !sioc_prev) begin
                if (cycle - last_sioc_fall < 2 * QUARTER && in_write && bits_seen != 0)
                    $fatal(1, "FAIL: SIO_C low for %0d clocks", cycle - last_sioc_fall);
                if (in_write) begin
                    if (cycle - last_siod_change < QUARTER) $fatal(1, "FAIL: SIO_D setup too short");
                    if (bits_seen > 27) $fatal(1, "FAIL: more than 27 bits in a write");
                    if (bits_seen == 27 && (siod || !siod_oe)) $fatal(1, "FAIL: SIO_D not low before stop");
                    if (bits_seen < 27) begin
                        bits[26 - bits_seen] <= siod;
                        driven[26 - bits_seen] <= siod_oe;
                    end
                    bits_seen <= bits_seen + 1;
                end
                last_sioc_rise <= cycle;
            end
            if (!sioc && sioc_prev) begin
                if (cycle - last_sioc_rise < 2 * QUARTER) $fatal(1, "FAIL: SIO_C high for %0d clocks", cycle - last_sioc_rise);
                last_sioc_fall <= cycle;
            end
        end
    end

    task automatic check_write();
        logic [15:0] want;
        if (bits_seen != 28) $fatal(1, "FAIL: write %0d has %0d bits", writes_seen, bits_seen);
        if (writes_seen >= table_len) $fatal(1, "FAIL: more writes than table entries");
        want = table_rom[writes_seen];
        if (bits[26:18] !== {8'h42, 1'b1} || bits[17:9] !== {want[15:8], 1'b1} || bits[8:0] !== {want[7:0], 1'b1})
            $fatal(1, "FAIL: write %0d bits %b, expected entry %04h", writes_seen, bits, want);
        if (driven !== 27'b111111110_111111110_111111110)
            $fatal(1, "FAIL: write %0d SIO_D drive pattern %b", writes_seen, driven);
        previous_was_reset = (want[15:8] == 8'h12) && want[7];
        writes_seen <= writes_seen + 1;
    endtask

    initial begin
        int clocks;
        $readmemh(TABLE, table_rom);
        table_len = 0;
        while (table_rom[table_len] !== 16'hFFFF) table_len++;
        if (table_len < 100) $fatal(1, "FAIL: table has only %0d entries", table_len);
        repeat (5) @(negedge clk);
        rst = 0;
        reset_released = cycle;
        clocks = 0;
        while (!done) begin
            @(negedge clk);
            clocks++;
            if (clocks > 2000000) $fatal(1, "FAIL: table not finished");
        end
        repeat (10 * QUARTER) @(negedge clk);
        if (writes_seen != table_len) $fatal(1, "FAIL: %0d writes seen, table has %0d", writes_seen, table_len);
        if (entries_sent != 8'(table_len)) $fatal(1, "FAIL: entries_sent %0d", entries_sent);
        if (!sioc || siod_oe) $fatal(1, "FAIL: bus not idle after done");
        $display("PASS: SCCB wrote all %0d table entries in order (start, ID 42, register, value, stop), %0d clocks",
                 table_len, clocks);
        $finish;
    end
endmodule
