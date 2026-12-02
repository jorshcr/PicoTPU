`timescale 1ns / 1ps
// FramePrep on MemArbiter port 3 -> MemArbiter -> MemPort64ToMig -> MigUiModel.
// The frame region is preloaded with a real val2017 image converted to RGB565 by int_ref
// (software/golden/gen_camera_tests.py writes hardware/sim/camera/, never committed); after
// FramePrep, every word of the 256 x 256 x 3 input map must equal int_ref.frame_prep packed by
// int_ref.pack_fmap, the guard words after the map must be untouched and the frame unchanged.
// Prints SKIP when the data has not been generated.
module FramePrep_tb;
    localparam real CLK_HALF_NS = 6.154;              // 81.25 MHz
    localparam logic [23:0] FRAME_BASE = 24'h000000;  // export_ddr.py FRAME
    localparam logic [23:0] MAP_BASE = 24'h013000;    // export_ddr.py FMAP_A (network input)
    localparam int FRAME_WORDS = 76800;
    localparam int MAP_WORDS = 24576;
    localparam int GUARD_WORDS = 8;
    localparam logic [63:0] GUARD = 64'hDEAD_BEEF_A5A5_5A5A;
    localparam string DIR = "camera/";

    logic clk = 0, rst = 1;
    logic start = 0;
    wire busy, done;

    wire fp_req_valid, fp_req_we;
    wire [23:0] fp_req_addr;
    wire [63:0] fp_req_wdata;
    wire [3:0] req_ready, rsp_valid;
    wire [63:0] rsp_rdata;
    logic [23:0] req_addr [0:3];
    logic [63:0] req_wdata [0:3];
    wire m_req_valid, m_req_we, m_req_ready, m_rsp_valid, adapter_idle;
    wire [23:0] m_req_addr;
    wire [63:0] m_req_wdata, m_rsp_rdata;
    wire [26:0] app_addr;
    wire [2:0] app_cmd;
    wire app_en, app_rdy, app_wdf_end, app_wdf_wren, app_wdf_rdy;
    wire app_rd_data_valid, app_rd_data_end;
    wire [127:0] app_wdf_data, app_rd_data;
    wire [15:0] app_wdf_mask;

    FramePrep dut (.clk, .rst, .start, .frame_base(FRAME_BASE), .map_base(MAP_BASE), .busy, .done,
        .m_req_valid(fp_req_valid), .m_req_we(fp_req_we), .m_req_addr(fp_req_addr),
        .m_req_wdata(fp_req_wdata), .m_req_ready(req_ready[3]),
        .m_rsp_valid(rsp_valid[3]), .m_rsp_rdata(rsp_rdata));
    always_comb begin
        for (int i = 0; i < 4; i++) begin
            req_addr[i] = '0;
            req_wdata[i] = '0;
        end
        req_addr[3] = fp_req_addr;
        req_wdata[3] = fp_req_wdata;
    end
    MemArbiter arbiter (.*,
        .req_valid({fp_req_valid, 3'b000}), .req_we({fp_req_we, 3'b000}));
    MemPort64ToMig adapter (.idle(adapter_idle), .*);
    MigUiModel mig (.*);
    always #(CLK_HALF_NS) clk = ~clk;

    logic [63:0] frame [0:FRAME_WORDS-1];
    logic [63:0] expected [0:MAP_WORDS-1];

    function automatic logic [63:0] ddr_word(input int addr);
        return mig.mem[addr >> 1][64 * (addr & 1) +: 64];
    endfunction
    task automatic set_ddr_word(input int addr, input logic [63:0] value);
        mig.mem[addr >> 1][64 * (addr & 1) +: 64] = value;
    endtask

    initial begin
        int fd, clocks, errors;
        fd = $fopen({DIR, "expected.hex"}, "r");
        if (fd == 0) begin
            $display("SKIP: run software/golden/gen_camera_tests.py first");
            $finish;
        end
        $fclose(fd);
        $readmemh({DIR, "frame.hex"}, frame);
        $readmemh({DIR, "expected.hex"}, expected);
        for (int i = 0; i < FRAME_WORDS; i++) set_ddr_word(FRAME_BASE + i, frame[i]);
        for (int i = 0; i < MAP_WORDS + GUARD_WORDS; i++) set_ddr_word(MAP_BASE + i, GUARD);

        repeat (5) @(negedge clk);
        rst = 0;
        repeat (5) @(negedge clk);
        start = 1;
        @(negedge clk);
        start = 0;
        if (!busy) $fatal(1, "FAIL: FramePrep not busy after start");
        clocks = 0;
        while (!done) begin
            @(negedge clk);
            clocks++;
            if (clocks > 2000000) $fatal(1, "FAIL: FramePrep did not finish");
        end
        repeat (40) @(negedge clk);   // last writes drain through the adapter

        errors = 0;
        for (int i = 0; i < MAP_WORDS; i++) begin
            if (ddr_word(MAP_BASE + i) !== expected[i]) begin
                if (errors < 5)
                    $display("FAIL map word %0d (y %0d xb %0d c %0d): expected %016h got %016h",
                             i, i / 96, (i / 3) % 32, i % 3, expected[i], ddr_word(MAP_BASE + i));
                errors++;
            end
        end
        for (int i = MAP_WORDS; i < MAP_WORDS + GUARD_WORDS; i++)
            if (ddr_word(MAP_BASE + i) !== GUARD) begin
                $display("FAIL guard word %0d after the map was written", i - MAP_WORDS);
                errors++;
            end
        for (int i = 0; i < FRAME_WORDS; i++)
            if (ddr_word(FRAME_BASE + i) !== frame[i]) begin
                $display("FAIL frame word %0d changed", i);
                errors++;
                break;
            end
        if (errors != 0) $fatal(1, "FAIL: %0d mismatched words", errors);
        $display("PASS: FramePrep matches int_ref.frame_prep on a val2017 frame, all %0d map words, %0d clocks",
                 MAP_WORDS, clocks);
        $finish;
    end
endmodule
