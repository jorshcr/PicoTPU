`timescale 1ns/1ps
// Three rotating slots. Within each slot, store each channel's row as
// ceil(width/8) consecutive words. Lane zero is the least significant byte.
module Line_Buffer #(
    parameter int WORDS_PER_SLOT = 2048,
    parameter int AW = $clog2(WORDS_PER_SLOT)
)(
    input logic clk,
    input logic wr_en,
    input logic [1:0] wr_slot,
    input logic [AW-1:0] wr_word,
    input logic [63:0] wr_data,
    input logic rd_en,
    input logic [1:0] rd_slot,
    input logic [AW-1:0] rd_word [0:15],
    output logic [127:0] rd_data
);
    // One bank per horizontal pixel lane. Each bank performs one synchronous
    // byte read per clock, even when the window crosses a word boundary.
    for (genvar lane=0; lane<16; lane++) begin : bank
        (* ram_style="block" *) logic [7:0] memory [0:3*(WORDS_PER_SLOT/2)-1];
        always_ff @(posedge clk) begin
            if (wr_en && wr_word[0] == (lane/8))
                memory[wr_slot*(WORDS_PER_SLOT/2) + wr_word[AW-1:1]] <= wr_data[8*(lane%8) +: 8];
            if (rd_en)
                rd_data[8*lane +: 8] <= memory[rd_slot*(WORDS_PER_SLOT/2) + rd_word[lane]];
        end
    end
endmodule
