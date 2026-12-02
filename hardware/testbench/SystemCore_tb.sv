`timescale 1ns / 1ps
// SystemCore (the full demo logic) with MigUiModel in place of the MIG, Ov7670CameraModel on
// its own 100 MHz PCLK and a PC model on the UART (CLKS_PER_BIT 4 for speed), running the
// reduced 256 x 256 network from software/golden/gen_system_tests.py (data/system).
// Sequence, as on the board:
// - STATUS reads INIT (0x00) while the SCCB table is being written, then WAIT_MODEL (0x01);
// - the model is uploaded with UART WRITE frames of 512 words, then START mode 1
//   (MODEL_LOADED): STATUS 0x42 (model loaded, READY);
// - BTNC through the real debouncer: capture and FramePrep, STATUS 0xC7 (frame ready, CAPTURED);
// - BTNC again: the network runs; STATUS is polled until done: 0x52 (done, no error, READY),
//   LEDs 010011, the display's run time matches the clocks counted here at CLKS_PER_MS = 1000;
// - the OUTPUT region, read back over the UART, must equal int_ref's output for the camera
//   frame (int_ref.frame_prep, then the reduced network).
// Mutation: one weight word is re-uploaded with a flipped bit, START mode 4 (CAPTURE_RUN)
// captures and runs again, and the output read back must now differ from int_ref.
module SystemCore_tb;
    localparam string DIR = "../testbench/data/system/";
    localparam real CLK_HALF_NS = 6.154;              // 81.25 MHz
    localparam int CLKS_PER_BIT = 4;
    localparam real BIT_NS = CLKS_PER_BIT * 2 * CLK_HALF_NS;
    localparam int CLKS_PER_MS = 1000;
    localparam logic [7:0] CMD_WRITE = 8'h02, CMD_READ = 8'h03, CMD_START = 8'h04, CMD_STATUS = 8'h05;
    localparam logic [7:0] ACK = 8'h06;
    localparam int MAX_MODEL_WORDS = 8192;

    logic clk = 0;
    logic ui_clk_sync_rst = 1, init_calib_complete = 0;
    logic btnc = 0, btnu = 0, uart_rx_pin = 1;
    wire uart_tx_pin, dp, cam_sioc, cam_siod_out, cam_siod_oe;
    wire [5:0] led;
    wire [6:0] seg;
    wire [7:0] an;
    wire cam_pclk, cam_vsync, cam_href;
    wire [7:0] cam_data;
    wire [26:0] app_addr;
    wire [2:0] app_cmd;
    wire app_en, app_rdy, app_wdf_end, app_wdf_wren, app_wdf_rdy;
    wire app_rd_data_valid, app_rd_data_end;
    wire [127:0] app_wdf_data, app_rd_data;
    wire [15:0] app_wdf_mask;

    logic [31:0] params [0:6];
    logic [63:0] model [0:MAX_MODEL_WORDS-1];
    logic [63:0] expected [0:1023];

    SystemCore #(.TABLE_FILE({DIR, "layer_table.mem"}), .NUM_STEPS(15),
                 .CLKS_PER_BIT(CLKS_PER_BIT), .TIMEOUT_CLKS(200000), .CLKS_PER_MS(CLKS_PER_MS),
                 .SCCB_TABLE_FILE("../rtl/ov7670_rgb565_vga.mem"), .SCCB_QUARTER_CLKS(5),
                 .SCCB_STARTUP_CLKS(100), .SCCB_RESET_WAIT_CLKS(3000)) dut (
        .ui_clk(clk), .*);
    MigUiModel #(.MEM_WORDS(1 << 17)) mig (.clk(clk), .rst(ui_clk_sync_rst), .*);
    Ov7670CameraModel #(.PCLK_HALF_NS(5.0)) camera (.pclk(cam_pclk), .vsync(cam_vsync),
        .href(cam_href), .data(cam_data));
    always #(CLK_HALF_NS) clk = ~clk;

    // Clocks from each net_start to net_done, for the display check
    longint run_clocks = 0;
    logic counting = 0;
    always @(posedge clk) begin
        if (dut.net_start) begin
            counting <= 1;
            run_clocks <= 0;
        end else if (counting && dut.net_done) begin
            counting <= 0;
        end else if (counting) begin
            run_clocks <= run_clocks + 1;
        end
    end

    // PC receiver: every byte the bridge sends, sampled mid-bit
    logic [7:0] rx_q [$];
    initial begin
        logic [7:0] b;
        forever begin
            @(negedge uart_tx_pin);
            #(BIT_NS * 1.5);
            for (int i = 0; i < 8; i++) begin
                b[i] = uart_tx_pin;
                #(BIT_NS);
            end
            if (uart_tx_pin !== 1'b1) $fatal(1, "PC receiver: bad stop bit");
            rx_q.push_back(b);
        end
    end

    task automatic pc_send_byte(input logic [7:0] b);
        uart_rx_pin = 0;
        #(BIT_NS);
        for (int i = 0; i < 8; i++) begin
            uart_rx_pin = b[i];
            #(BIT_NS);
        end
        uart_rx_pin = 1;
        #(BIT_NS);
    endtask

    task automatic get_byte(output logic [7:0] b);
        int waited = 0;
        while (rx_q.size() == 0) begin
            @(posedge clk);
            waited++;
            if (waited > 200000) $fatal(1, "FAIL: no response byte within 200000 clocks");
        end
        b = rx_q.pop_front();
    endtask

    // One command: frame out (0xA5, cmd, addr, count, payload, checksum), then its ACK with
    // n_extra extra bytes and n_words data words
    task automatic transact(input logic [7:0] cmd, input logic [23:0] addr, input logic [15:0] count,
                            input logic [63:0] payload [$], input int n_extra, input int n_words,
                            output logic [7:0] extra [$], output logic [63:0] data [$]);
        logic [7:0] bytes [$];
        logic [7:0] b, sum;
        logic [63:0] w;
        bytes = {cmd, addr[7:0], addr[15:8], addr[23:16], count[7:0], count[15:8]};
        foreach (payload[i]) for (int k = 0; k < 8; k++) bytes.push_back(payload[i][8*k +: 8]);
        sum = 0;
        foreach (bytes[i]) sum += bytes[i];
        pc_send_byte(8'hA5);
        foreach (bytes[i]) pc_send_byte(bytes[i]);
        pc_send_byte(sum);
        extra = {};
        data = {};
        get_byte(b);
        if (b != 8'h5A) $fatal(1, "FAIL: response sync %h", b);
        get_byte(b);
        if (b != cmd) $fatal(1, "FAIL: response cmd %h, expected %h", b, cmd);
        sum = b;
        get_byte(b);
        if (b != ACK) $fatal(1, "FAIL: cmd %h answered %h", cmd, b);
        sum += b;
        for (int i = 0; i < n_extra; i++) begin
            get_byte(b);
            sum += b;
            extra.push_back(b);
        end
        for (int n = 0; n < n_words; n++) begin
            for (int i = 0; i < 8; i++) begin
                get_byte(b);
                sum += b;
                w[8*i +: 8] = b;
            end
            data.push_back(w);
        end
        get_byte(b);
        if (b != sum) $fatal(1, "FAIL: cmd %h response checksum", cmd);
    endtask

    task automatic pc_status(output logic [7:0] s);
        logic [7:0] extra [$];
        logic [63:0] none [$], data [$];
        transact(CMD_STATUS, 0, 0, none, 1, 0, extra, data);
        s = extra[0];
    endtask

    task automatic pc_start(input logic [7:0] mode);
        logic [7:0] extra [$];
        logic [63:0] none [$], data [$];
        transact(CMD_START, {16'b0, mode}, 0, none, 0, 0, extra, data);
    endtask

    task automatic pc_read(input int addr, input int count, output logic [63:0] data [$]);
        logic [7:0] extra [$];
        logic [63:0] none [$];
        transact(CMD_READ, 24'(addr), 16'(count), none, 0, count, extra, data);
    endtask

    task automatic upload_model();
        logic [7:0] extra [$];
        logic [63:0] payload [$], data [$];
        for (int off = 0; off < params[1]; off += 512) begin
            payload = {};
            for (int i = off; i < off + 512 && i < params[1]; i++) payload.push_back(model[i]);
            transact(CMD_WRITE, 24'(params[0] + off), 16'(payload.size()), payload, 0, 0, extra, data);
        end
    endtask

    // Poll STATUS every 20000 clocks (a PC polling over USB) until (status & mask) != 0
    task automatic wait_status(input logic [7:0] mask, input int max_polls, output logic [7:0] s);
        for (int n = 0; n < max_polls; n++) begin
            repeat (20000) @(posedge clk);
            pc_status(s);
            if ((s & mask) != 0) return;
        end
        $fatal(1, "FAIL: STATUS %h after %0d polls, waiting for mask %h", s, max_polls, mask);
    endtask

    // Press a button through the real debouncer (2^20 stable clocks), then release it
    task automatic press_btnc();
        wait (!dut.btnc_level);
        btnc = 1;
        wait (dut.btnc_level);
        repeat (10) @(posedge clk);
        btnc = 0;
    endtask

    function automatic logic [15:0] to_bcd(input longint v);
        return {4'(v / 1000 % 10), 4'(v / 100 % 10), 4'(v / 10 % 10), 4'(v % 10)};
    endfunction

    task automatic expect_status(input logic [7:0] want, input string what);
        logic [7:0] s;
        pc_status(s);
        if (s != want) $fatal(1, "FAIL: %s: STATUS %h, expected %h", what, s, want);
        $display("PASS %s: STATUS %h", what, s);
    endtask

    // Read OUTPUT over the UART; returns the number of words that differ from int_ref
    task automatic output_mismatches(output int errors);
        logic [63:0] data [$];
        pc_read(params[2], params[3], data);
        errors = 0;
        foreach (data[i]) if (data[i] !== expected[i]) errors++;
    endtask

    initial begin
        logic [7:0] s;
        logic [63:0] payload [$], data [$];
        logic [7:0] extra [$];
        int errors;
        longint want_ms;
        $readmemh({DIR, "params.hex"}, params);
        $readmemh({DIR, "model.hex"}, model, 0, params[1] - 1);
        $readmemh({DIR, "output.hex"}, expected, 0, params[3] - 1);
        for (int i = 0; i < (1 << 17); i++) mig.mem[i] = {2{64'h0BAD_F00D_0BAD_F00D}};

        repeat (10) @(negedge clk);
        ui_clk_sync_rst = 0;
        repeat (10) @(negedge clk);
        init_calib_complete = 1;
        repeat (10) @(negedge clk);
        expect_status(8'h00, "init (SCCB table being written)");
        wait (dut.sccb_done);
        expect_status(8'h01, "wait_model (calibrated, camera configured)");

        upload_model();
        pc_start(8'd1);
        expect_status(8'h42, "model_loaded (READY)");
        $display("PASS upload: %0d model words over the UART", params[1]);

        press_btnc();
        wait_status(8'h80, 200, s);
        if (s != 8'hC7) $fatal(1, "FAIL: after capture STATUS %h, expected c7", s);
        if (led != 6'b000111) $fatal(1, "FAIL: captured LEDs %b", led);
        $display("PASS capture: BTNC captured and prepared a frame, STATUS %h, LEDs %b", s, led);

        press_btnc();
        wait_status(8'h30, 400, s);
        if (s != 8'h52) $fatal(1, "FAIL: after the run STATUS %h, expected 52", s);
        if (led != 6'b010011) $fatal(1, "FAIL: done LEDs %b", led);
        // The controller also counts the clock net_done is seen, so allow one more millisecond
        want_ms = run_clocks / CLKS_PER_MS;
        if (dut.run_ms_bcd != to_bcd(want_ms) && dut.run_ms_bcd != to_bcd((run_clocks + 1) / CLKS_PER_MS))
            $fatal(1, "FAIL: display run time %h, %0d clocks counted", dut.run_ms_bcd, run_clocks);
        $display("PASS run: BTNC ran the network, STATUS %h, LEDs %b, display %h ms for %0d clocks",
                 s, led, dut.run_ms_bcd, run_clocks);

        output_mismatches(errors);
        if (errors != 0) $fatal(1, "FAIL: %0d of %0d output words differ from int_ref", errors, params[3]);
        $display("PASS output: all %0d OUTPUT words read over the UART match int_ref", params[3]);

        // Mutation: one corrupted weight word, then capture and run again from the UART
        payload = {model[params[5]] ^ 64'(params[6])};
        transact(CMD_WRITE, 24'(params[0] + params[5]), 1, payload, 0, 0, extra, data);
        pc_start(8'd4);
        wait_status(8'h30, 600, s);
        if (s != 8'h52) $fatal(1, "FAIL: mutation run STATUS %h, expected 52", s);
        output_mismatches(errors);
        if (errors == 0) $fatal(1, "FAIL: corrupted weight word not detected in the output");
        $display("PASS mutation: corrupted weight word %0d gives %0d of %0d mismatching output words (CAPTURE_RUN over UART)",
                 params[5], errors, params[3]);
        $display("PASS: SystemCore demo flow (SCCB, upload, MODEL_LOADED, capture, run, STATUS, output) matches int_ref");
        $finish;
    end
endmodule
