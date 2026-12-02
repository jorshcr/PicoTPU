`timescale 1ns / 1ps
// MemArbiter + MemPort64ToMig + MigUiModel with four random requesters.
// Rates differ and requesters 2 and 3 go idle for long stretches. Each writes and reads its
// own region and a shared region all four overlap in. Each keeps at most 15 reads in flight.
// The scoreboard follows the arbiter's accept order: every read must return the latest value
// written to that address by anyone, and only to the requester that issued it. Fairness: an
// active requester never waits through more than 3 grants to others.
// Runs under 0%, 25% and 75% MIG stalls, 40k requests each.
module MemArbiter_tb;
    logic clk = 0, rst = 1;
    logic [3:0] req_valid = 0, req_we = 0;
    logic [23:0] req_addr [0:3];
    logic [63:0] req_wdata [0:3];
    wire [3:0] req_ready, rsp_valid;
    wire [63:0] rsp_rdata;
    wire m_req_valid, m_req_we, m_req_ready, m_rsp_valid, idle;
    wire [23:0] m_req_addr;
    wire [63:0] m_req_wdata, m_rsp_rdata;
    wire [26:0] app_addr;
    wire [2:0] app_cmd;
    wire app_en, app_rdy, app_wdf_end, app_wdf_wren, app_wdf_rdy;
    wire app_rd_data_valid, app_rd_data_end;
    wire [127:0] app_wdf_data, app_rd_data;
    wire [15:0] app_wdf_mask;

    MemArbiter arbiter (.*);
    MemPort64ToMig adapter (.*);
    MigUiModel mig (.*);
    always #5 clk = ~clk;

    localparam int PER_PHASE = 40000;
    // Per requester: chance to request per clock while active, and active/idle stretch lengths
    int rate_pct [0:3] = '{90, 50, 10, 70};
    int active_len [0:3] = '{100000, 100000, 300, 150};
    int idle_len [0:3] = '{0, 0, 3000, 2000};

    logic [63:0] shadow [int];
    logic [63:0] exp_q [0:3][$];
    int phase_left [0:3], wait_grants [0:3], max_wait = 0;
    bit active [0:3], accepted_last [0:3];
    bit traffic_on = 0;
    longint accepted = 0, reads = 0, writes = 0, checked = 0, cycle = 0;
    longint per_req [0:3];

    always @(posedge clk) cycle++;

    task automatic new_request(input int i);
        int a;
        req_valid[i] = 0;
        if (!traffic_on || !active[i] || $urandom_range(0, 99) >= rate_pct[i]) return;
        // Shared region at 4096..4127, private region at 1024*i
        if ($urandom_range(0, 99) < 40) a = 4096 + $urandom_range(0, 31);
        else a = 1024 * i + $urandom_range(0, 63);
        req_valid[i] = 1;
        req_we[i] = ($urandom_range(0, 1) == 1) || (exp_q[i].size() >= 15);
        req_addr[i] = a;
        req_wdata[i] = {$urandom, $urandom};
    endtask

    always @(negedge clk) if (!rst) begin
        // Responses: one requester at a time, only the one that issued the read
        if ($countones(rsp_valid) > 1) $fatal(1, "Response to more than one requester");
        for (int i = 0; i < 4; i++) if (rsp_valid[i]) begin
            logic [63:0] expected;
            if (exp_q[i].size() == 0) $fatal(1, "Requester %0d got a response it did not ask for", i);
            expected = exp_q[i].pop_front();
            if (rsp_rdata !== expected)
                $fatal(1, "Requester %0d read %h, expected %h", i, rsp_rdata, expected);
            checked++;
        end
        // Active/idle stretches, then new requests where the last one was taken or none is up
        for (int i = 0; i < 4; i++) begin
            phase_left[i]--;
            if (phase_left[i] <= 0) begin
                active[i] = !active[i] || (idle_len[i] == 0);
                phase_left[i] = active[i] ? active_len[i] : idle_len[i];
            end
            if (accepted_last[i] || !req_valid[i]) new_request(i);
        end
        #1;
        // Ready has settled for the requests now driven: record the one the next edge accepts
        for (int i = 0; i < 4; i++) begin
            accepted_last[i] = req_valid[i] && req_ready[i];
            if (accepted_last[i]) begin
                int a;
                a = req_addr[i];
                accepted++; per_req[i]++;
                if (req_we[i]) begin
                    shadow[a] = req_wdata[i]; writes++;
                end else begin
                    exp_q[i].push_back(shadow.exists(a) ? shadow[a] : 64'd0); reads++;
                end
                for (int j = 0; j < 4; j++) begin
                    if (j == i) wait_grants[j] = 0;
                    else if (req_valid[j]) wait_grants[j]++;
                    if (wait_grants[j] > max_wait) max_wait = wait_grants[j];
                    if (wait_grants[j] > 3)
                        $fatal(1, "Requester %0d waited through %0d grants", j, wait_grants[j]);
                end
            end
        end
    end

    initial begin
        int stalls [0:2] = '{0, 25, 75};
        longint phase_start;
        int t;
        for (int i = 0; i < 65536; i++) mig.mem[i] = '0;
        for (int i = 0; i < 4; i++) begin
            req_addr[i] = 0; req_wdata[i] = 0; active[i] = 1; phase_left[i] = active_len[i];
            per_req[i] = 0; wait_grants[i] = 0; accepted_last[i] = 0;
        end
        repeat (4) @(negedge clk);
        rst = 0;
        foreach (stalls[s]) begin
            mig.rdy_stall_pct = stalls[s];
            mig.wdf_stall_pct = stalls[s];
            phase_start = accepted;
            traffic_on = 1;
            t = 0;
            while (accepted - phase_start < PER_PHASE) begin
                @(negedge clk);
                if (++t > 3000000) $fatal(1, "Phase timed out");
            end
            traffic_on = 0;
            t = 0;
            while (req_valid != 0 || !idle ||
                   exp_q[0].size() + exp_q[1].size() + exp_q[2].size() + exp_q[3].size() != 0) begin
                @(negedge clk);
                if (++t > 100000) $fatal(1, "Drain timed out");
            end
            $display("PASS stalls %0d%%: %0d requests", stalls[s], accepted - phase_start);
        end
        if (checked != reads) $fatal(1, "Checked %0d of %0d reads", checked, reads);
        $display("PASS per requester: %0d %0d %0d %0d accepted; max wait %0d grants",
                 per_req[0], per_req[1], per_req[2], per_req[3], max_wait);
        $display("PASS: MemArbiter %0d requests (%0d reads, %0d writes), every read routed and checked, fair within 3 grants",
                 accepted, reads, writes);
        $finish;
    end
endmodule
