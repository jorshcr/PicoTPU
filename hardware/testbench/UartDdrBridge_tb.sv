`timescale 1ns / 1ps
// UartDdrBridge (MemArbiter port 2) -> MemArbiter -> MemPort64ToMig -> MigUiModel, driven by a
// PC-side serial model at exactly 3 Mbaud (333.333 ns bits) against the bridge's 27 clocks
// per bit at 81.25 MHz, so the 0.31% baud mismatch is exercised.
// Checks: PING, STATUS, START, a bad-checksum WRITE (NAK, nothing written), bad counts and an
// unknown command (NAK with reason), a timed-out partial frame and a framing error (frame
// dropped, link recovers), 64 KB written in random-size frames and read back in random-size
// frames (also compared in DDR directly), and frames_received.
// +drop_rsp drops one read response on its way to the bridge (mutation: must be caught).
module UartDdrBridge_tb;
    localparam real CLK_HALF_NS = 6.154;          // 81.25 MHz
    localparam real BIT_NS = 1000.0 / 3.0;        // 3 Mbaud PC
    localparam int TIMEOUT_CLKS = 20000;
    localparam logic [23:0] BASE = 24'h012345;    // odd: both 64-bit halves of MIG words
    localparam int TEST_WORDS = 8192;             // 64 KB

    logic clk = 0, rst = 1;
    logic uart_rx_pin = 1;
    wire uart_tx_pin;
    logic [7:0] status_in = 8'hA3;
    wire start_pulse, rx_byte, tx_active, last_nak, frame_lost;
    wire [7:0] start_mode;
    wire [15:0] frames_received;

    wire br_req_valid, br_req_we;
    wire [23:0] br_req_addr;
    wire [63:0] br_req_wdata;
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

    // Mutation hook: drop the 100th read response to the bridge
    logic drop_enable = 0;
    int responses_seen = 0;
    wire drop_now = drop_enable && rsp_valid[2] && responses_seen == 99;
    always @(posedge clk) if (rsp_valid[2]) responses_seen <= responses_seen + 1;

    UartDdrBridge #(.CLKS_PER_BIT(27), .TIMEOUT_CLKS(TIMEOUT_CLKS)) dut (.*,
        .m_req_valid(br_req_valid), .m_req_we(br_req_we), .m_req_addr(br_req_addr),
        .m_req_wdata(br_req_wdata), .m_req_ready(req_ready[2]),
        .m_rsp_valid(rsp_valid[2] && !drop_now), .m_rsp_rdata(rsp_rdata));
    always_comb begin
        for (int i = 0; i < 4; i++) begin
            req_addr[i] = '0;
            req_wdata[i] = '0;
        end
        req_addr[2] = br_req_addr;
        req_wdata[2] = br_req_wdata;
    end
    MemArbiter arbiter (.*,
        .req_valid({1'b0, br_req_valid, 2'b00}), .req_we({1'b0, br_req_we, 2'b00}));
    MemPort64ToMig adapter (.idle(adapter_idle), .*);
    MigUiModel mig (.*);
    always #(CLK_HALF_NS) clk = ~clk;
    always @(negedge clk) if (rsp_valid[0] || rsp_valid[1] || rsp_valid[3]) $fatal(1, "Response routed to an idle arbiter port");

    int start_pulses = 0, frames_lost = 0, frames_sent = 0;
    logic [7:0] last_start_mode = 0;
    always @(posedge clk) begin
        if (start_pulse) start_pulses <= start_pulses + 1;
        if (start_pulse) last_start_mode <= start_mode;
        if (frame_lost) frames_lost <= frames_lost + 1;
    end

    // PC receiver: every byte the bridge sends, sampled mid-bit at the PC's own baud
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

    function automatic logic [63:0] ddr_word(input int a);
        if (a % 2) return mig.mem[a / 2][127:64];
        return mig.mem[a / 2][63:0];
    endfunction

    task automatic pc_send_byte(input logic [7:0] b, input logic stop = 1'b1);
        uart_rx_pin = 0;
        #(BIT_NS);
        for (int i = 0; i < 8; i++) begin
            uart_rx_pin = b[i];
            #(BIT_NS);
        end
        uart_rx_pin = stop;
        #(BIT_NS);
        uart_rx_pin = 1;
    endtask

    // One frame: 0xA5, cmd, addr, count, payload, checksum (optionally wrong)
    task automatic send_frame(input logic [7:0] cmd, input logic [23:0] addr, input logic [15:0] count,
                              input logic [63:0] payload [$], input logic bad_sum = 0);
        logic [7:0] bytes [$];
        logic [7:0] sum;
        bytes = {cmd, addr[7:0], addr[15:8], addr[23:16], count[7:0], count[15:8]};
        foreach (payload[w]) for (int i = 0; i < 8; i++) bytes.push_back(payload[w][8*i +: 8]);
        sum = 0;
        foreach (bytes[i]) sum += bytes[i];
        pc_send_byte(8'hA5);
        foreach (bytes[i]) pc_send_byte(bytes[i]);
        pc_send_byte(bad_sum ? sum ^ 8'h01 : sum);
        frames_sent++;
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

    // Read one response and check sync, command, code and checksum
    task automatic read_response(input logic [7:0] cmd, input logic [7:0] code, input int n_extra,
                                 input int n_words, output logic [7:0] extra [$], output logic [63:0] data [$]);
        logic [7:0] b, sum;
        logic [63:0] w;
        extra = {};
        data = {};
        get_byte(b);
        if (b != 8'h5A) $fatal(1, "FAIL: response sync %h", b);
        get_byte(b);
        if (b != cmd) $fatal(1, "FAIL: response cmd %h, expected %h", b, cmd);
        sum = b;
        get_byte(b);
        if (b != code) $fatal(1, "FAIL: cmd %h response code %h, expected %h", cmd, b, code);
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
        if (b != sum) $fatal(1, "FAIL: cmd %h response checksum %h, expected %h", cmd, b, sum);
        if (rx_q.size() != 0) $fatal(1, "FAIL: %0d extra bytes after cmd %h response", rx_q.size(), cmd);
    endtask

    logic [63:0] model [0:TEST_WORDS-1];

    initial begin
        logic [7:0] extra [$];
        logic [63:0] data [$], payload [$], none [$];
        int done, n;
        drop_enable = $test$plusargs("drop_rsp");
        for (int i = 0; i < 65536; i++) mig.mem[i] = '0;
        repeat (10) @(negedge clk);
        rst = 0;
        repeat (10) @(negedge clk);

        send_frame(8'h01, 0, 0, none);
        read_response(8'h01, 8'h06, 5, 0, extra, data);
        if (extra != '{8'h59, 8'h4F, 8'h4C, 8'h4F, 8'h01}) $fatal(1, "FAIL: PING reply %p", extra);
        $display("PASS ping: ID YOLO version 1");

        send_frame(8'h05, 0, 0, none);
        read_response(8'h05, 8'h06, 1, 0, extra, data);
        if (extra[0] != 8'hA3) $fatal(1, "FAIL: STATUS %h", extra[0]);
        $display("PASS status: status byte a3");

        send_frame(8'h04, 24'h000003, 0, none);
        read_response(8'h04, 8'h06, 0, 0, extra, data);
        if (start_pulses != 1) $fatal(1, "FAIL: %0d start pulses", start_pulses);
        if (last_start_mode != 8'd3) $fatal(1, "FAIL: start_mode %0d, expected 3", last_start_mode);
        $display("PASS start: one start pulse, start_mode 3 from the address field");

        // Bad checksum: NAK reason 1 and DDR untouched
        payload = {};
        for (int i = 0; i < 16; i++) payload.push_back({$urandom, $urandom});
        send_frame(8'h02, BASE, 16, payload, 1);
        read_response(8'h02, 8'h15, 1, 0, extra, data);
        if (extra[0] != 8'd1 || !last_nak) $fatal(1, "FAIL: bad checksum reason %0d", extra[0]);
        repeat (100) @(negedge clk);
        for (int i = 0; i < 16; i++)
            if (ddr_word(BASE + i) != 0) $fatal(1, "FAIL: NAKed frame wrote word %0d", i);
        $display("PASS nak: bad checksum gives NAK reason 1, nothing written");

        // Bad counts and an unknown command
        payload = {};
        for (int i = 0; i < 513; i++) payload.push_back(64'hDEAD_0000_0000_0000 + i);
        send_frame(8'h02, BASE, 513, payload);
        read_response(8'h02, 8'h15, 1, 0, extra, data);
        if (extra[0] != 8'd2) $fatal(1, "FAIL: WRITE 513 reason %0d", extra[0]);
        send_frame(8'h03, BASE, 0, none);
        read_response(8'h03, 8'h15, 1, 0, extra, data);
        if (extra[0] != 8'd2) $fatal(1, "FAIL: READ 0 reason %0d", extra[0]);
        send_frame(8'h7E, 0, 0, none);
        read_response(8'h7E, 8'h15, 1, 0, extra, data);
        if (extra[0] != 8'd3) $fatal(1, "FAIL: unknown command reason %0d", extra[0]);
        for (int i = 0; i < 16; i++)
            if (ddr_word(BASE + i) != 0) $fatal(1, "FAIL: oversized WRITE wrote word %0d", i);
        $display("PASS counts: WRITE 513 and READ 0 give reason 2, command 7e gives reason 3");

        // A partial frame times out, a framing error drops a frame; the link recovers
        pc_send_byte(8'hA5);
        pc_send_byte(8'h02);
        pc_send_byte(8'h00);
        repeat (TIMEOUT_CLKS + 100) @(negedge clk);
        pc_send_byte(8'hA5);
        pc_send_byte(8'h01);
        pc_send_byte(8'h00, 1'b0);
        repeat (100) @(negedge clk);
        if (frames_lost != 2 || rx_q.size() != 0) $fatal(1, "FAIL: %0d frames dropped", frames_lost);
        send_frame(8'h01, 0, 0, none);
        read_response(8'h01, 8'h06, 5, 0, extra, data);
        $display("PASS resync: timed-out and framing-error frames dropped, PING answers after");

        // 64 KB in random-size WRITE frames
        for (int i = 0; i < TEST_WORDS; i++) model[i] = {$urandom, $urandom};
        done = 0;
        while (done < TEST_WORDS) begin
            n = $urandom_range(1, 512);
            if (n > TEST_WORDS - done) n = TEST_WORDS - done;
            payload = {};
            for (int i = 0; i < n; i++) payload.push_back(model[done + i]);
            send_frame(8'h02, BASE + done, n, payload);
            read_response(8'h02, 8'h06, 0, 0, extra, data);
            done += n;
        end
        $display("PASS write: %0d words (64 KB) written in random-size frames, all ACKed", TEST_WORDS);

        // Read back in random-size READ frames
        done = 0;
        while (done < TEST_WORDS) begin
            n = $urandom_range(1, 1500);
            if (n > TEST_WORDS - done) n = TEST_WORDS - done;
            send_frame(8'h03, BASE + done, n, none);
            read_response(8'h03, 8'h06, 0, n, extra, data);
            for (int i = 0; i < n; i++)
                if (data[i] !== model[done + i])
                    $fatal(1, "FAIL: read word %0d: got %h expected %h", done + i, data[i], model[done + i]);
            done += n;
        end
        for (int i = 0; i < TEST_WORDS; i++)
            if (ddr_word(BASE + i) !== model[i]) $fatal(1, "FAIL: DDR word %0d differs", i);
        $display("PASS read: 64 KB read back in random-size frames, matches the data and DDR");

        if (frames_received != frames_sent) $fatal(1, "FAIL: frames_received %0d, sent %0d", frames_received, frames_sent);
        $display("PASS: UART bridge protocol, %0d frames, 64 KB write and read-back", frames_sent);
        $finish;
    end
endmodule
