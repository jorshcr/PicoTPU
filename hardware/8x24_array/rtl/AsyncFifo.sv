`timescale 1ns / 1ps

// AsyncFifo: dual-clock FIFO of 2^ADDR_BITS words of WIDTH bits, for data crossing between
// two unrelated clocks (plain RTL, simulates in Verilator).
// Write side (wr_clk, wr_rst): wr_en pushes wr_data when !full; a push while full is dropped.
// Read side (rd_clk, rd_rst): rd_data is the oldest word while !empty (show-ahead), rd_en pops.
// Each side keeps an ADDR_BITS+1 bit binary pointer and its Gray code copy; only the Gray copy
// crosses, through a 2-flop synchronizer, so a sample taken mid-change is the old or new value.
// full and empty are registered and conservative: they clear 3 clocks of their own side after
// the other side frees a word or pushes one.
// Timing: a pushed word is visible on the read side 3 rd_clk edges after the push.

module AsyncFifo #(
    parameter int WIDTH = 64,
    parameter int ADDR_BITS = 5
) (
    // Write side
    input  logic wr_clk, wr_rst,
    input  logic wr_en,
    input  logic [WIDTH-1:0] wr_data,
    output logic full,

    //-------------------------------------------//

    // Read side
    input  logic rd_clk, rd_rst,
    input  logic rd_en,
    output logic [WIDTH-1:0] rd_data,
    output logic empty
);
    localparam int DEPTH = 1 << ADDR_BITS;

    logic [WIDTH-1:0] memory [0:DEPTH-1];
    logic [ADDR_BITS:0] wr_bin, wr_gray, rd_bin, rd_gray;
    (* ASYNC_REG = "TRUE" *) logic [ADDR_BITS:0] rd_gray_meta, rd_gray_sync;  // in wr_clk
    (* ASYNC_REG = "TRUE" *) logic [ADDR_BITS:0] wr_gray_meta, wr_gray_sync;  // in rd_clk

    function automatic logic [ADDR_BITS:0] to_gray(input logic [ADDR_BITS:0] bin);
        return bin ^ (bin >> 1);
    endfunction

    wire push = wr_en && !full;
    wire pop = rd_en && !empty;
    wire [ADDR_BITS:0] wr_bin_next = wr_bin + {{ADDR_BITS{1'b0}}, push};
    wire [ADDR_BITS:0] rd_bin_next = rd_bin + {{ADDR_BITS{1'b0}}, pop};
    wire [ADDR_BITS:0] wr_gray_next = to_gray(wr_bin_next);
    wire [ADDR_BITS:0] rd_gray_next = to_gray(rd_bin_next);

    // Full when the write pointer is one lap ahead: in Gray code the top two bits differ
    wire full_next = (wr_gray_next == {~rd_gray_sync[ADDR_BITS:ADDR_BITS-1],
                                       rd_gray_sync[ADDR_BITS-2:0]});
    wire empty_next = (rd_gray_next == wr_gray_sync);

    // Output Function Logic
    assign rd_data = memory[rd_bin[ADDR_BITS-1:0]];  // distributed RAM, asynchronous read

    // Write side: storage, pointer, read pointer synchronizer
    always_ff @(posedge wr_clk) begin
        if (push) memory[wr_bin[ADDR_BITS-1:0]] <= wr_data;
    end
    always_ff @(posedge wr_clk) begin
        if (wr_rst) begin
            wr_bin <= 0;
            wr_gray <= 0;
            rd_gray_meta <= 0;
            rd_gray_sync <= 0;
            full <= 0;
        end else begin
            wr_bin <= wr_bin_next;
            wr_gray <= wr_gray_next;
            rd_gray_meta <= rd_gray;
            rd_gray_sync <= rd_gray_meta;
            full <= full_next;
        end
    end

    // Read side: pointer, write pointer synchronizer
    always_ff @(posedge rd_clk) begin
        if (rd_rst) begin
            rd_bin <= 0;
            rd_gray <= 0;
            wr_gray_meta <= 0;
            wr_gray_sync <= 0;
            empty <= 1;
        end else begin
            rd_bin <= rd_bin_next;
            rd_gray <= rd_gray_next;
            wr_gray_meta <= wr_gray;
            wr_gray_sync <= wr_gray_meta;
            empty <= empty_next;
        end
    end

endmodule
