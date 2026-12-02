`timescale 1ns / 1ps
// MAC: Multiply and Accumulate Module. Takes two inputs, and adds their product to a accumulated sum.
// The two inputs are passed along at the end of the clock cycle
// Uses 1 DSP / MAC 
(* use_dsp = "yes" *)
module MAC (
    input logic clk, rst, clear, en,
    input logic signed [7:0] inA, inB,
    output logic [7:0] passA, passB,
    output logic signed [31:0] acc
);

    // Reset must span a rising clock edge; no extra compute latency is added.
    always_ff @(posedge clk) begin
        if (rst || clear) acc <= 0;
        else if (en) acc <= acc + inA * inB;
    end
    // Synchronous reset: rst comes from TileController's decoded array_rst, which can glitch.
    always_ff @(posedge clk) begin
        if (rst) begin
            passA <= 0;
            passB <= 0;
        end else if (en && !clear) begin
            passA <= inA;
            passB <= inB;
        end
    end
endmodule


