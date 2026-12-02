`timescale 1ns / 1ps

// InputTileLoader: im2col load of one input tile (output row y, x-block xb) into the input buffer.
// Input buffer word k = (c*KS + ky)*KS + kx holds the 8 pixels x = 8xb..8xb+7 shifted by kx-1
// (the SpatialWindowGen k-order). For each kernel row, reads Cin words of each needed x-block
// (xb-1, xb, xb+1 for 3x3; xb for 1x1) into three stage RAMs, waits for every response, then
// writes the KS*Cin words of that kernel row: channel outer, kx inner, stride KS*KS per channel.
// Blocks outside the image are marked invalid and read as zero.
// Inputs: start pulse with y and xb, layer config, stage RAM writes routed by ReadRouter.
// Outputs: memory read requests with their tags, input buffer writes, done pulse.
// Stage RAMs and word assembly live in Im2colWordBuilder.
// Timing: per kernel row, about 5 + (valid blocks)*(Cin + 3) + read latency + KS*Cin + 3 clocks.

module InputTileLoader (
    input  logic clk, rst,

    // Op control from TransferEngine
    input  logic start,
    input  logic [8:0] y,
    input  logic [5:0] xb,
    output logic done,

    // Layer config from LayerController
    input  logic [8:0] height,
    input  logic [6:0] x_blocks,
    input  logic [10:0] cin,
    input  logic k3,
    input  logic [23:0] in_base,

    //-------------------------------------------//

    // Memory read requests; req_ready already includes the in-flight limit
    output logic req_valid,
    output logic [23:0] req_addr,
    output logic [1:0] req_block,
    output logic [13:0] req_index,
    input  logic req_ready,

    // Stage RAM writes from ReadRouter
    input  logic stage_we,
    input  logic [1:0] stage_block,
    input  logic [9:0] stage_index,
    input  logic [63:0] stage_data,
    input  logic router_idle,

    // Input buffer writes
    output logic ibuf_we,
    output logic [13:0] ibuf_addr,
    output logic [63:0] ibuf_data
);
    typedef enum logic [3:0] {
        IDLE, ROW_SETUP, BLOCK_SETUP, BLOCK_MUL, BLOCK_ADDR,
        ISSUE_READS, WAIT_READS, GEN_WORDS, GEN_DRAIN, DONE
    } state_t;
    state_t state;

    localparam logic [1:0] LEFT = 2'd0;
    localparam logic [1:0] CENTER = 2'd1;
    localparam logic [1:0] RIGHT = 2'd2;
    localparam logic [1:0] NO_BLOCK = 2'd3; // all blocks of this kernel row issued

    logic [8:0] y_latched, row_latched;
    logic [5:0] xb_latched;
    logic left_valid, center_valid, right_valid;
    logic [1:0] ky, kx, blk;
    logic [10:0] c_idx;
    logic [15:0] block_pos;
    logic [23:0] block_off, rd_addr;
    logic [13:0] chan_k, gen_k; // buffer address of (c, ky, kx = 0) and of the current word

    logic builder_busy;

    // Input row for this kernel row; padding rows are above 0 or at/after height
    wire [9:0] row_plus_ky_latched = {1'b0, y_latched} + {8'b0, ky};
    wire row_above = k3 && (row_plus_ky_latched == 0);
    wire [9:0] in_row = k3 ? row_plus_ky_latched - 10'd1 : row_plus_ky_latched;
    wire row_inside = !row_above && (in_row < {1'b0, height});
    wire [1:0] last_k = k3 ? 2'd2 : 2'd0;
    wire [3:0] k_per_channel = k3 ? 4'd9 : 4'd1;            // KS*KS words per channel
    wire [13:0] row_first_k = {11'b0, ky, 1'b0} + {12'b0, ky}; // ky*3; ky is 0 for 1x1
    wire [6:0] block_x = {1'b0, xb_latched} + {5'b0, blk} - 7'd1;
    logic blk_valid;
    always_comb begin
        case (blk)
            LEFT: blk_valid = left_valid;
            CENTER: blk_valid = center_valid;
            RIGHT: blk_valid = right_valid;
            default: blk_valid = 0;
        endcase
    end

    // Output Function Logic Based on States
    assign done = (state == DONE);
    assign req_valid = (state == ISSUE_READS);
    assign req_addr = rd_addr;
    assign req_block = blk;
    assign req_index = {3'b0, c_idx};

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            y_latched <= 0;
            xb_latched <= 0;
            row_latched <= 0;
            left_valid <= 0;
            center_valid <= 0;
            right_valid <= 0;
            ky <= 0;
            kx <= 0;
            blk <= 0;
            c_idx <= 0;
            block_pos <= 0;
            block_off <= 0;
            rd_addr <= 0;
            chan_k <= 0;
            gen_k <= 0;
        end else begin
            case (state)
                IDLE: begin
                    // data path
                    if (start) begin
                        y_latched <= y;
                        xb_latched <= xb;
                        ky <= 0;
                    end

                    // state transitions
                    if (start) state <= ROW_SETUP;
                end
                ROW_SETUP: begin
                    // data path
                    row_latched <= in_row[8:0];
                    left_valid <= row_inside && k3 && (xb_latched != 0);
                    center_valid <= row_inside;
                    right_valid <= row_inside && k3 && ({1'b0, xb_latched} + 7'd1 < x_blocks);
                    blk <= k3 ? LEFT : CENTER;

                    // state transitions
                    state <= BLOCK_SETUP;
                end
                BLOCK_SETUP: begin
                    // data path, first half of the address multiply
                    block_pos <= row_latched * x_blocks + {9'b0, block_x};
                    if (blk != NO_BLOCK && !blk_valid) blk <= blk + 1'b1;

                    // state transitions, invalid blocks are skipped one per clock
                    if (blk == NO_BLOCK) state <= WAIT_READS;
                    else if (blk_valid) state <= BLOCK_MUL;
                end
                BLOCK_MUL: begin
                    // data path, second half of the address multiply
                    block_off <= block_pos * cin;

                    // state transitions
                    state <= BLOCK_ADDR;
                end
                BLOCK_ADDR: begin
                    // data path
                    rd_addr <= in_base + block_off;
                    c_idx <= 0;

                    // state transitions
                    state <= ISSUE_READS;
                end
                ISSUE_READS: begin
                    // data path, one word per channel of this block
                    if (req_ready) begin
                        rd_addr <= rd_addr + 1'b1;
                        c_idx <= c_idx + 1'b1;
                        if (c_idx == cin - 1'b1) blk <= blk + 1'b1;
                    end

                    // state transitions
                    if (req_ready && c_idx == cin - 1'b1) state <= BLOCK_SETUP;
                end
                WAIT_READS: begin
                    // data path, first word of this kernel row is (c = 0, ky, kx = 0)
                    c_idx <= 0;
                    kx <= 0;
                    chan_k <= row_first_k;
                    gen_k <= row_first_k;

                    // state transitions, every stage word has landed
                    if (router_idle) state <= GEN_WORDS;
                end
                GEN_WORDS: begin
                    // data path, stage RAM read of channel c_idx for offset kx into word gen_k
                    if (kx == last_k) begin
                        kx <= 0;
                        c_idx <= c_idx + 1'b1;
                        chan_k <= chan_k + {10'b0, k_per_channel};
                        gen_k <= chan_k + {10'b0, k_per_channel};
                    end else begin
                        kx <= kx + 1'b1;
                        gen_k <= gen_k + 1'b1;
                    end

                    // state transitions
                    if (c_idx == cin - 1'b1 && kx == last_k) state <= GEN_DRAIN;
                end
                GEN_DRAIN: begin
                    // data path
                    if (!builder_busy && ky != last_k) ky <= ky + 1'b1;

                    // state transitions, last buffer write has completed
                    if (!builder_busy) begin
                        if (ky == last_k) state <= DONE;
                        else state <= ROW_SETUP;
                    end
                end
                DONE: begin
                    // state transitions
                    state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

    // Stage RAMs and kx byte selection; buffer writes land 2 clocks after each GEN_WORDS clock
    Im2colWordBuilder word_builder (
        .clk(clk), .rst(rst), .clear(state == IDLE),
        .stage_we(stage_we), .stage_block(stage_block), .stage_index(stage_index),
        .stage_data(stage_data),
        .rd_en(state == GEN_WORDS), .rd_index(c_idx[9:0]), .rd_sel(k3 ? kx : CENTER), .rd_k(gen_k),
        .left_valid(left_valid), .center_valid(center_valid), .right_valid(right_valid),
        .busy(builder_busy),
        .ibuf_we(ibuf_we), .ibuf_addr(ibuf_addr), .ibuf_data(ibuf_data)
    );

endmodule
