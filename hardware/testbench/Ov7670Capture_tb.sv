`timescale 1ns / 1ps
// Ov7670Capture on MemArbiter port 3 -> MemArbiter -> MemPort64ToMig -> MigUiModel, with an
// OV7670 bus model on its own PCLK, unrelated to ui_clk (81.25 MHz).
// Camera model, datasheet VGA frame timing in RGB565 (2 PCLK per pixel time tP): a line is
// 784 tP with HREF high for 640 tP; VSYNC is high for 3 lines, the first HREF line starts 17
// lines after VSYNC ends and 10 blank lines follow the last; 510 lines per frame. Data changes
// on the PCLK falling edge. Pixel (f, y, x) of frame f has a value with different high and low
// bytes, so a byte swap or a wrong frame is visible.
// Each capture is requested in the middle of frame k (line 200) and must contain frame k + 1
// (the next VSYNC), with every one of the 76800 words checked in DDR and the guard word after
// the frame untouched. Captures run at PCLK 24 MHz, 97.3 MHz and 34.1 MHz (PCLK/ui_clk ratios
// 0.30, 1.20, 0.42). A last capture with the MIG stalled 97% of clocks must report overflow,
// and a capture after it must be clean again.
module Ov7670Capture_tb;
    localparam real CLK_HALF_NS = 6.154;              // 81.25 MHz
    localparam logic [23:0] FRAME_BASE = 24'h000000;
    localparam int FRAME_WORDS = 76800;
    localparam int LINE_PCLK = 1568, HREF_PCLK = 1280;
    localparam int VSYNC_LINES = 3, BACK_LINES = 17, ACTIVE_LINES = 480, FRONT_LINES = 10;
    localparam logic [63:0] GUARD = 64'h0BAD_F00D_0BAD_F00D;

    logic clk = 0, rst = 1;
    logic capture_start = 0;
    wire busy, frame_done, capture_error;
    wire [16:0] words_written;

    // Camera bus
    real pclk_half_ns = 20.833;
    logic pclk = 0;
    logic cam_vsync = 0, cam_href = 0;
    logic [7:0] cam_data = 0;
    int frame_id = 0, cam_line = 0;

    wire cap_req_valid, cap_req_we;
    wire [23:0] cap_req_addr;
    wire [63:0] cap_req_wdata;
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

    Ov7670Capture dut (.clk, .rst, .capture_start, .frame_base(FRAME_BASE), .busy, .frame_done,
        .capture_error, .words_written, .pclk, .cam_vsync, .cam_href, .cam_data,
        .m_req_valid(cap_req_valid), .m_req_we(cap_req_we), .m_req_addr(cap_req_addr),
        .m_req_wdata(cap_req_wdata), .m_req_ready(req_ready[3]));
    always_comb begin
        for (int i = 0; i < 4; i++) begin
            req_addr[i] = '0;
            req_wdata[i] = '0;
        end
        req_addr[3] = cap_req_addr;
        req_wdata[3] = cap_req_wdata;
    end
    MemArbiter arbiter (.*,
        .req_valid({cap_req_valid, 3'b000}), .req_we({cap_req_we, 3'b000}));
    MemPort64ToMig adapter (.idle(adapter_idle), .*);
    MigUiModel mig (.*);
    always #(CLK_HALF_NS) clk = ~clk;
    always #(pclk_half_ns) pclk = ~pclk;
    always @(negedge clk) if (cap_req_valid && !cap_req_we) $fatal(1, "FAIL: capture issued a read");

    function automatic logic [15:0] pixel(input int f, input int y, input int x);
        logic [7:0] hi, lo;
        hi = 8'(y) ^ 8'(x >> 2);
        lo = 8'(x) + 8'(f * 37);
        return {hi, lo};
    endfunction

    function automatic logic [63:0] expected_word(input int f, input int i);
        int p;
        p = 4 * i;
        return {pixel(f, p / 640, p % 640 + 3), pixel(f, p / 640, p % 640 + 2),
                pixel(f, p / 640, p % 640 + 1), pixel(f, p / 640, p % 640)};
    endfunction

    function automatic logic [63:0] ddr_word(input int addr);
        return mig.mem[addr >> 1][64 * (addr & 1) +: 64];
    endfunction

    // Camera model: endless frames, outputs change on the PCLK falling edge
    initial begin
        forever begin
            frame_id++;
            cam_vsync = 1;
            for (cam_line = 0; cam_line < VSYNC_LINES; cam_line++) repeat (LINE_PCLK) @(negedge pclk);
            cam_vsync = 0;
            repeat (BACK_LINES * LINE_PCLK) @(negedge pclk);
            for (cam_line = 0; cam_line < ACTIVE_LINES; cam_line++) begin
                for (int b = 0; b < HREF_PCLK; b++) begin
                    logic [15:0] p;
                    @(negedge pclk);
                    p = pixel(frame_id, cam_line, b / 2);
                    cam_href = 1;
                    cam_data = (b % 2 == 0) ? p[15:8] : p[7:0];
                end
                @(negedge pclk);
                cam_href = 0;
                cam_data = 8'hXX;
                repeat (LINE_PCLK - HREF_PCLK - 1) @(negedge pclk);
            end
            cam_line = -1;
            repeat (FRONT_LINES * LINE_PCLK) @(negedge pclk);
        end
    end

    // Request a capture mid-frame and return the frame it must contain
    task automatic run_capture(output int want_frame);
        int k, clocks;
        for (int i = 0; i <= FRAME_WORDS; i++)
            mig.mem[(FRAME_BASE + i) >> 1][64 * ((FRAME_BASE + i) & 1) +: 64] = GUARD;
        wait (!cam_vsync && cam_line == 200);
        k = frame_id;
        want_frame = k + 1;
        @(negedge clk);
        capture_start = 1;
        @(negedge clk);
        capture_start = 0;
        clocks = 0;
        while (!frame_done) begin
            @(negedge clk);
            clocks++;
            if (clocks > 12000000) $fatal(1, "FAIL: capture did not finish");
        end
        if (frame_id != k + 1)
            $fatal(1, "FAIL: capture finished during camera frame %0d, requested in %0d", frame_id, k);
    endtask

    task automatic check_frame(input int f, input string label);
        int errors;
        errors = 0;
        if (capture_error) $fatal(1, "FAIL %s: capture_error set", label);
        if (words_written != 17'(FRAME_WORDS)) $fatal(1, "FAIL %s: %0d words written", label, words_written);
        for (int i = 0; i < FRAME_WORDS; i++) begin
            if (ddr_word(FRAME_BASE + i) !== expected_word(f, i)) begin
                if (errors < 5)
                    $display("FAIL %s word %0d (y %0d x %0d): expected %016h got %016h", label, i,
                             4 * i / 640, 4 * i % 640, expected_word(f, i), ddr_word(FRAME_BASE + i));
                errors++;
            end
        end
        if (ddr_word(FRAME_BASE + FRAME_WORDS) !== GUARD) $fatal(1, "FAIL %s: wrote past the frame", label);
        if (errors != 0) $fatal(1, "FAIL %s: %0d of %0d words wrong", label, errors, FRAME_WORDS);
        $display("PASS %s: frame %0d captured after a mid-frame request, all %0d words match",
                 label, f, FRAME_WORDS);
    endtask

    initial begin
        int f;
        repeat (20) @(negedge clk);   // PCLK runs during reset, so the PCLK side resets too
        rst = 0;
        repeat (10) @(negedge clk);

        pclk_half_ns = 20.833;        // 24 MHz
        run_capture(f);
        check_frame(f, "pclk 24.0 MHz");
        pclk_half_ns = 5.1385;        // 97.3 MHz, faster than ui_clk
        run_capture(f);
        check_frame(f, "pclk 97.3 MHz");
        pclk_half_ns = 14.663;        // 34.1 MHz
        run_capture(f);
        check_frame(f, "pclk 34.1 MHz");

        // MIG almost always stalled: the FIFO must overflow and the error must be reported
        mig.rdy_stall_pct = 97;
        mig.wdf_stall_pct = 97;
        pclk_half_ns = 5.1385;
        run_capture(f);
        if (!capture_error) $fatal(1, "FAIL overflow: no capture_error with the MIG stalled");
        if (words_written >= 17'(FRAME_WORDS)) $fatal(1, "FAIL overflow: all words written");
        $display("PASS overflow: capture_error with the MIG stalled 97%%, %0d words written", words_written);
        mig.rdy_stall_pct = 25;
        mig.wdf_stall_pct = 25;
        run_capture(f);
        check_frame(f, "after overflow");

        $display("PASS: Ov7670Capture, 4 clean captures at 3 PCLK/ui_clk ratios and an overflow");
        $finish;
    end
endmodule
