`timescale 1ns / 1ps

// MigUiModel (simulation only): 7-series MIG user interface backed by MEM_WORDS x 128-bit
// words (default 2^16; 2^23 is the full 128 MB of the Nexys A7 DDR2).
// app_rdy and app_wdf_rdy drop on rdy_stall_pct / wdf_stall_pct percent of clocks (default 25,
// set hierarchically by the TB). Write data beats queue until their
// write command; reads return in order after a random 8 to 20 clock latency.
// $fatal on a write command with no queued data, a misaligned or out-of-range address,
// or a data beat without app_wdf_end.
// Load and inspect contents through mem[] (TB hierarchical access).

module MigUiModel #(
    parameter int MEM_WORDS = 65536
) (
    input  logic clk, rst,
    input  logic [26:0] app_addr,
    input  logic [2:0] app_cmd,
    input  logic app_en,
    output logic app_rdy,
    input  logic [127:0] app_wdf_data,
    input  logic app_wdf_end,
    input  logic app_wdf_wren,
    input  logic [15:0] app_wdf_mask,
    output logic app_wdf_rdy,
    output logic [127:0] app_rd_data,
    output logic app_rd_data_valid,
    output logic app_rd_data_end
);
    logic [127:0] mem [0:MEM_WORDS-1];
    logic [127:0] wdata_q [$];
    logic [15:0] wmask_q [$];
    logic [127:0] rdata_q [$];
    longint rtime_q [$];
    longint now = 0, last_return = 0;
    int rdy_stall_pct = 25;
    int wdf_stall_pct = 25;

    assign app_rd_data_end = app_rd_data_valid;

    always @(posedge clk) begin
        now++;
        if (rst) begin
            app_rdy <= 0;
            app_wdf_rdy <= 0;
            app_rd_data_valid <= 0;
            wdata_q.delete();
            wmask_q.delete();
            rdata_q.delete();
            rtime_q.delete();
            last_return = now;
        end else begin
            // Data beat accepted before (or with) its command
            if (app_wdf_wren && app_wdf_rdy) begin
                if (!app_wdf_end) $fatal(1, "MIG model: data beat without app_wdf_end");
                wdata_q.push_back(app_wdf_data);
                wmask_q.push_back(app_wdf_mask);
            end
            if (app_en && app_rdy) begin
                if (app_addr[2:0] != 0 || app_addr[26:3] >= MEM_WORDS)
                    $fatal(1, "MIG model: bad address %h", app_addr);
                if (app_cmd == 3'b000) begin
                    logic [127:0] d;
                    logic [15:0] m;
                    if (wdata_q.size() == 0) $fatal(1, "MIG model: write command without data");
                    d = wdata_q.pop_front();
                    m = wmask_q.pop_front();
                    for (int b = 0; b < 16; b++)
                        if (!m[b]) mem[app_addr[26:3]][8*b +: 8] <= d[8*b +: 8];
                end else if (app_cmd == 3'b001) begin
                    longint t;
                    t = now + 8 + $urandom_range(0, 12);
                    if (t <= last_return) t = last_return + 1;
                    last_return = t;
                    rdata_q.push_back(mem[app_addr[26:3]]);
                    rtime_q.push_back(t);
                end else begin
                    $fatal(1, "MIG model: unsupported command %b", app_cmd);
                end
            end
            // In-order read return
            if (rtime_q.size() != 0 && rtime_q[0] <= now) begin
                app_rd_data_valid <= 1;
                app_rd_data <= rdata_q.pop_front();
                void'(rtime_q.pop_front());
            end else begin
                app_rd_data_valid <= 0;
            end
            app_rdy <= ($urandom_range(0, 99) >= rdy_stall_pct);
            app_wdf_rdy <= ($urandom_range(0, 99) >= wdf_stall_pct);
        end
    end

endmodule
