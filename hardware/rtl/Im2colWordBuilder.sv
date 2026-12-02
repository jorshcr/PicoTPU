`timescale 1ns / 1ps

// Im2colWordBuilder: three stage RAMs (left, center, right x-block, 1024 x 64 each) holding one
// kernel row of Cin words, and the kx byte selection that turns them into input buffer words.
// Inputs: stage RAM writes routed by ReadRouter; read requests (channel, kx select, input
// buffer address k) from InputTileLoader; which blocks are valid (invalid blocks read as zero).
// Outputs: registered input buffer writes at the requested address k, and busy while a word
// is still in the pipeline.
// Timing: read request to buffer write is 2 clocks (one-cycle RAM read, one registered write).

module Im2colWordBuilder (
    input  logic clk, rst,
    input  logic clear, // empty the write pipeline between tiles

    // Stage RAM writes from ReadRouter
    input  logic stage_we,
    input  logic [1:0] stage_block,
    input  logic [9:0] stage_index,
    input  logic [63:0] stage_data,

    // Word requests from InputTileLoader
    input  logic rd_en,
    input  logic [9:0] rd_index,
    input  logic [1:0] rd_sel, // kx for 3x3, 1 (center) for 1x1
    input  logic [13:0] rd_k,  // input buffer address of this word
    input  logic left_valid, center_valid, right_valid,
    output logic busy,

    //-------------------------------------------//

    // Input buffer writes
    output logic ibuf_we,
    output logic [13:0] ibuf_addr,
    output logic [63:0] ibuf_data
);
    localparam logic [1:0] LEFT = 2'd0;
    localparam logic [1:0] CENTER = 2'd1;

    logic [63:0] left_ram [0:1023];
    logic [63:0] center_ram [0:1023];
    logic [63:0] right_ram [0:1023];
    logic [63:0] left_q, center_q, right_q;
    logic rd_valid_q;
    logic [1:0] sel_q;
    logic [13:0] k_q;
    logic [63:0] left_word, center_word, right_word, gen_word;

    assign busy = rd_valid_q || ibuf_we;

    // Stage RAM write port
    always_ff @(posedge clk) begin
        if (stage_we) begin
            case (stage_block)
                LEFT: left_ram[stage_index] <= stage_data;
                CENTER: center_ram[stage_index] <= stage_data;
                default: right_ram[stage_index] <= stage_data;
            endcase
        end
    end

    // Stage RAM read, one-cycle latency, data valid next clock
    always_ff @(posedge clk) begin
        left_q <= left_ram[rd_index];
        center_q <= center_ram[rd_index];
        right_q <= right_ram[rd_index];
    end

    // Lane l of the word for offset kx holds pixel 8xb + l + kx - 1
    assign left_word = left_valid ? left_q : 64'd0;
    assign center_word = center_valid ? center_q : 64'd0;
    assign right_word = right_valid ? right_q : 64'd0;
    always_comb begin
        case (sel_q)
            // kx = 0: left byte 7, then center bytes 0 to 6
            2'd0: gen_word = {center_word[55:0], left_word[63:56]};
            // kx = 2: center bytes 1 to 7, then right byte 0
            2'd2: gen_word = {right_word[7:0], center_word[63:8]};
            // kx = 1, or any 1x1 kernel: center block unshifted
            default: gen_word = center_word;
        endcase
    end

    // Registered input buffer write, one clock after the stage RAM read
    always_ff @(posedge clk) begin
        if (rst || clear) begin
            rd_valid_q <= 0;
            sel_q <= 0;
            ibuf_we <= 0;
            ibuf_addr <= 0;
            ibuf_data <= 0;
            k_q <= 0;
        end else begin
            rd_valid_q <= rd_en;
            sel_q <= rd_sel;
            k_q <= rd_k;
            ibuf_we <= rd_valid_q;
            ibuf_addr <= k_q;
            ibuf_data <= gen_word;
        end
    end

endmodule
