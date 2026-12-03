`timescale 1ns / 1ps

// SevenSegHex: shows a 32-bit value as 8 hex digits on the Nexys A7 display (digit 7 leftmost).
// Inputs: value. Outputs: seg = {CG, CF, CE, CD, CC, CB, CA} and an, both active low; dp off.
// Timing: one digit lit at a time for 2^17 clocks (1.6 ms at 81.25 MHz), 78 Hz refresh.

module SevenSegHex (
    input  logic clk, rst,
    input  logic [31:0] value,
    output logic [6:0] seg,
    output logic dp,
    output logic [7:0] an
);
    logic [19:0] refresh_count;
    logic [3:0] digit;

    wire [2:0] digit_index = refresh_count[19:17];

    always_ff @(posedge clk) begin
        if (rst) refresh_count <= 0;
        else refresh_count <= refresh_count + 1'b1;
    end

    always_comb begin
        digit = value[4*digit_index +: 4];
        an = ~(8'b1 << digit_index);
        dp = 1'b1;
        // Segments a..g on bits 0..6, lit when low
        case (digit)
            4'h0: seg = 7'b1000000;
            4'h1: seg = 7'b1111001;
            4'h2: seg = 7'b0100100;
            4'h3: seg = 7'b0110000;
            4'h4: seg = 7'b0011001;
            4'h5: seg = 7'b0010010;
            4'h6: seg = 7'b0000010;
            4'h7: seg = 7'b1111000;
            4'h8: seg = 7'b0000000;
            4'h9: seg = 7'b0010000;
            4'hA: seg = 7'b0001000;
            4'hB: seg = 7'b0000011;
            4'hC: seg = 7'b1000110;
            4'hD: seg = 7'b0100001;
            4'hE: seg = 7'b0000110;
            default: seg = 7'b0001110;
        endcase
    end

endmodule
