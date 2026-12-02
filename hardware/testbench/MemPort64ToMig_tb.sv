`timescale 1ns / 1ps
// MemPort64ToMig through MigUiModel. Random mixed reads and writes over 256 8-byte words
// (both halves of 128 MIG words), including back-to-back read-after-write to the same address,
// under every combination of 0%, 25% and 75% stalls on app_rdy and app_wdf_rdy.
// The scoreboard follows request order: each read must return the latest value written
// before it. Then a throughput check: with no stalls, 1000 sequential reads must reach the
// MIG in under 1100 clocks.
module MemPort64ToMig_tb;
    logic clk = 0, rst = 1;
    logic m_req_valid = 0, m_req_we = 0;
    logic [23:0] m_req_addr = 0;
    logic [63:0] m_req_wdata = 0;
    wire m_req_ready, m_rsp_valid, idle;
    wire [63:0] m_rsp_rdata;
    wire [26:0] app_addr;
    wire [2:0] app_cmd;
    wire app_en, app_rdy, app_wdf_end, app_wdf_wren, app_wdf_rdy;
    wire app_rd_data_valid, app_rd_data_end;
    wire [127:0] app_wdf_data, app_rd_data;
    wire [15:0] app_wdf_mask;

    MemPort64ToMig dut (.*);
    MigUiModel mig (.*);
    always #5 clk = ~clk;

    localparam int PER_PHASE = 12000;
    logic [63:0] shadow [0:1023];
    logic [63:0] exp_q [$];
    longint cycle = 0, accepted = 0, checked = 0, reads = 0, writes = 0, raw_pairs = 0;
    longint mig_reads = 0;
    bit traffic_on = 0, seq_mode = 0, accepted_last = 0, prev_write = 0;
    int seq_next = 0, idle_pct = 10;
    logic [23:0] last_wr_addr = 0;

    always @(posedge clk) begin
        cycle++;
        if (app_en && app_rdy && app_cmd == 3'b001) mig_reads++;
    end

    // Next request: idle, a read of the address written by the previous request, or random
    task automatic new_request();
        int r;
        m_req_valid = 0;
        if (seq_mode) begin
            if (seq_next < 1000) begin
                m_req_valid = 1; m_req_we = 0; m_req_addr = seq_next; seq_next++;
            end
        end else if (traffic_on && $urandom_range(0, 99) >= idle_pct) begin
            r = $urandom_range(0, 99);
            m_req_valid = 1;
            if (r < 35 && prev_write) begin
                m_req_we = 0; m_req_addr = last_wr_addr; raw_pairs++;
            end else begin
                m_req_we = (r < 58);
                m_req_addr = $urandom_range(0, 255);
                m_req_wdata = {$urandom, $urandom};
            end
        end
    endtask

    always @(negedge clk) if (!rst) begin
        if (m_rsp_valid) begin
            logic [63:0] expected;
            if (exp_q.size() == 0) $fatal(1, "Response with no read outstanding");
            expected = exp_q.pop_front();
            if (m_rsp_rdata !== expected)
                $fatal(1, "Read data %h, expected %h (response %0d)", m_rsp_rdata, expected, checked);
            checked++;
        end
        if (accepted_last || !m_req_valid) new_request();
        // ready is registered, so its value now is what the next rising edge uses
        accepted_last = m_req_valid && m_req_ready;
        if (accepted_last) begin
            accepted++;
            prev_write = m_req_we;
            if (m_req_we) begin
                shadow[m_req_addr[9:0]] = m_req_wdata;
                last_wr_addr = m_req_addr; writes++;
            end else begin
                exp_q.push_back(shadow[m_req_addr[9:0]]);
                reads++;
            end
        end
    end

    task automatic drain();
        int t;
        t = 0;
        while (exp_q.size() != 0 || !idle || m_req_valid) begin
            @(negedge clk);
            t++;
            if (t > 100000) $fatal(1, "Drain timed out");
        end
    endtask

    initial begin
        int stalls [0:2] = '{0, 25, 75};
        longint start, phase_start, t0;
        for (int i = 0; i < 65536; i++) mig.mem[i] = '0;
        for (int i = 0; i < 1024; i++) shadow[i] = '0;
        repeat (4) @(negedge clk);
        rst = 0;
        foreach (stalls[a]) foreach (stalls[b]) begin
            mig.rdy_stall_pct = stalls[a];
            mig.wdf_stall_pct = stalls[b];
            phase_start = accepted;
            t0 = cycle;
            traffic_on = 1;
            while (accepted - phase_start < PER_PHASE) begin
                @(negedge clk);
                if (cycle - t0 > 2000000) $fatal(1, "Phase timed out");
            end
            traffic_on = 0;
            drain();
            $display("PASS stalls app_rdy=%0d%% app_wdf_rdy=%0d%%: %0d requests in %0d clocks",
                     stalls[a], stalls[b], accepted - phase_start, cycle - t0);
        end
        if (checked != reads) $fatal(1, "Checked %0d of %0d reads", checked, reads);
        $display("PASS scoreboard: %0d requests (%0d reads, %0d writes, %0d read-after-write), all reads checked",
                 accepted, reads, writes, raw_pairs);

        // Throughput: 1000 sequential reads, no stalls
        mig.rdy_stall_pct = 0;
        mig.wdf_stall_pct = 0;
        repeat (4) @(negedge clk);
        mig_reads = 0;
        start = cycle;
        seq_mode = 1;
        while (mig_reads < 1000) begin
            @(posedge clk);
            if (cycle - start > 5000) $fatal(1, "Throughput run timed out");
        end
        start = cycle - start;
        drain();
        if (start >= 1100) $fatal(1, "1000 sequential reads took %0d clocks", start);
        $display("PASS throughput: 1000 sequential reads issued to the MIG in %0d clocks", start);
        $display("PASS: MemPort64ToMig %0d requests checked under 9 stall mixes, throughput %0d clocks / 1000 reads",
                 accepted, start);
        $finish;
    end
endmodule
