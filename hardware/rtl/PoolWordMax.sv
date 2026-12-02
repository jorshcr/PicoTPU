`timescale 1ns / 1ps

// PoolWordMax: combinational 2x2 max for one output word (8 int8 lanes) of PoolEngine.
// Inputs: four input words, rows r0/r1 by blocks b0/b1, and which of their lanes hold real
// pixels; lanes outside the image read as -128 (the stride-1 bottom/right padding).
//   word_a = (r0, b0), word_b = (r1, b0), word_c = (r0, b1), word_d = (r1, b1).
// Stride 2: output lane l is the max of input x = 2l, 2l+1 (lanes 0..3 from b0, 4..7 from b1).
// Stride 1: output lane l is the max of input x = l, l+1 (lane 7 takes lane 0 of b1).
// Output lanes at or beyond lanes_out are zero, as in the feature map layout.
// Timing: combinational.

module PoolWordMax (
    input  logic stride2,
    input  logic [63:0] word_a, word_b, word_c, word_d,
    input  logic [3:0] lanes0,     // real pixels in block b0 (0..8)
    input  logic [3:0] lanes1,     // real pixels in block b1 (0 if b1 is past the row)
    input  logic row1_valid,       // row r1 is inside the image
    input  logic [3:0] lanes_out,  // real pixels in the output block (1..8)
    output logic [63:0] word_out
);
    logic signed [7:0] a [0:7], b [0:7], c [0:7], d [0:7];
    logic signed [7:0] v0 [0:7], v1 [0:7];
    logic signed [7:0] s2 [0:7], s1 [0:7];

    function automatic logic signed [7:0] max8(input logic signed [7:0] x, y);
        return (x > y) ? x : y;
    endfunction

    always_comb begin
        // Padding and lanes past the image are -128 so they never win a max
        for (int l = 0; l < 8; l++) begin
            a[l] = (l < lanes0) ? $signed(word_a[8*l +: 8]) : -8'sd128;
            b[l] = (row1_valid && l < lanes0) ? $signed(word_b[8*l +: 8]) : -8'sd128;
            c[l] = (l < lanes1) ? $signed(word_c[8*l +: 8]) : -8'sd128;
            d[l] = (row1_valid && l < lanes1) ? $signed(word_d[8*l +: 8]) : -8'sd128;
            // Vertical pairs first
            v0[l] = max8(a[l], b[l]);
            v1[l] = max8(c[l], d[l]);
        end
        // Stride 2: adjacent pairs compacted, b0 into lanes 0..3 and b1 into lanes 4..7
        for (int l = 0; l < 4; l++) begin
            s2[l] = max8(v0[2*l], v0[2*l + 1]);
            s2[l + 4] = max8(v1[2*l], v1[2*l + 1]);
        end
        // Stride 1: each lane with its right neighbour, lane 7 with lane 0 of b1
        for (int l = 0; l < 7; l++) s1[l] = max8(v0[l], v0[l + 1]);
        s1[7] = max8(v0[7], v1[0]);
        for (int l = 0; l < 8; l++) begin
            if (l >= lanes_out) word_out[8*l +: 8] = 8'd0;
            else if (stride2) word_out[8*l +: 8] = s2[l];
            else word_out[8*l +: 8] = s1[l];
        end
    end

endmodule
