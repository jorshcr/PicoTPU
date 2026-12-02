`timescale 1ns / 1ps
// xpm_fifo_async simulation model (simulation only, never synthesized): a behavioural stand-in
// for the Vivado macro with the features MIG_read.sv uses (first-word fall-through, prog_full,
// reset-busy flags), so the planar engine's testbenches run under Verilator. Pointers cross the
// clocks through 2 registers each way; $fatal on overflow. Vivado uses its own xpm_fifo_async.
module xpm_fifo_async #(
    parameter string FIFO_MEMORY_TYPE = "auto", parameter int FIFO_WRITE_DEPTH = 32,
    parameter int WRITE_DATA_WIDTH = 32, parameter int READ_DATA_WIDTH = 32,
    parameter string READ_MODE = "fwft", parameter int FIFO_READ_LATENCY = 0,
    parameter int PROG_FULL_THRESH = 16, parameter string USE_ADV_FEATURES = "0002",
    parameter int CDC_SYNC_STAGES = 2
) (
    input  logic rst, wr_clk, rd_clk,
    input  logic [WRITE_DATA_WIDTH-1:0] din,
    input  logic wr_en, rd_en, sleep, injectsbiterr, injectdbiterr,
    output logic prog_full, wr_rst_busy, rd_rst_busy, empty,
    output logic [READ_DATA_WIDTH-1:0] dout
);
    logic [WRITE_DATA_WIDTH-1:0] mem [0:FIFO_WRITE_DEPTH-1];
    int unsigned wp = 0, rp = 0, wp_s1 = 0, wp_s2 = 0, rp_s1 = 0, rp_s2 = 0;
    int wr_busy_count = 0, rd_busy_count = 0;
    assign dout = mem[rp % FIFO_WRITE_DEPTH];
    assign empty = (wp_s2 == rp);
    assign prog_full = (wp - rp_s2) >= PROG_FULL_THRESH;
    assign wr_rst_busy = wr_busy_count != 0;
    assign rd_rst_busy = rd_busy_count != 0;
    always @(posedge wr_clk) begin
        if (rst) begin wp <= 0; wr_busy_count <= 4; end
        else begin
            if (wr_busy_count != 0) wr_busy_count <= wr_busy_count - 1;
            rp_s1 <= rp; rp_s2 <= rp_s1;
            if (wr_en && !wr_rst_busy) begin
                if (wp - rp_s2 >= FIFO_WRITE_DEPTH) $fatal(1, "xpm stand-in: overflow");
                mem[wp % FIFO_WRITE_DEPTH] <= din; wp <= wp + 1;
            end
        end
    end
    always @(posedge rd_clk) begin
        if (rst) begin rp <= 0; rd_busy_count <= 4; wp_s1 <= 0; wp_s2 <= 0; end
        else begin
            if (rd_busy_count != 0) rd_busy_count <= rd_busy_count - 1;
            wp_s1 <= wp; wp_s2 <= wp_s1;
            if (rd_en && !empty) rp <= rp + 1;
        end
    end
endmodule
