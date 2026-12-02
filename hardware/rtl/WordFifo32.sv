`timescale 1ns / 1ps

// WordFifo32: 32-deep, 64-bit synchronous FIFO with show-ahead output (rd_data is the head
// word whenever empty is low). Used by UartDdrBridge to hold read responses.
// Inputs: push with wr_data, pop. Outputs: rd_data, empty, count (0..32).
// The writer must not push when count is 32; UartDdrBridge reserves space before each read.
// Timing: a pushed word is visible at rd_data the clock after the push.

module WordFifo32 (
    input  logic clk, rst,
    input  logic push,
    input  logic [63:0] wr_data,
    input  logic pop,
    output logic [63:0] rd_data,
    output logic empty,
    output logic [5:0] count
);
    logic [63:0] mem [0:31];
    logic [4:0] wr_ptr, rd_ptr;

    // Output Function Logic Based on States
    assign rd_data = mem[rd_ptr];
    assign empty = (count == 0);

    always_ff @(posedge clk) begin
        if (push) mem[wr_ptr] <= wr_data;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            wr_ptr <= 0;
            rd_ptr <= 0;
            count <= 0;
        end else begin
            if (push) wr_ptr <= wr_ptr + 1'b1;
            if (pop && !empty) rd_ptr <= rd_ptr + 1'b1;
            if (push && !(pop && !empty)) count <= count + 1'b1;
            else if (!push && (pop && !empty)) count <= count - 1'b1;
        end
    end

endmodule
