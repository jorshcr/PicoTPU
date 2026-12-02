`timescale 1ns / 1ps

// WeightBiasLoader: LOAD_WB for one filter group g. Reads K weight words into weight buffer
// addresses 0..K-1 and the group's 4 bias words, then writes the 8 biases into the
// PostProcessor one per clock and pulses the layer shift write.
// Inputs: start pulse with group, layer config, bias words routed back by ReadRouter.
// Outputs: memory read requests with their tags, PostProcessor bias/shift writes, done pulse.
// Weight words are written to the buffer by TransferEngine straight from ReadRouter.
// Timing: K + 4 accepted reads + read latency + 13 clocks.

module WeightBiasLoader (
    input  logic clk, rst,

    // Op control from TransferEngine
    input  logic start,
    input  logic [6:0] group,
    output logic done,

    // Layer config from LayerController
    input  logic [13:0] k_words,
    input  logic [3:0] shift,
    input  logic [23:0] w_base, b_base,

    //-------------------------------------------//

    // Memory read requests; req_ready already includes the in-flight limit
    output logic req_valid,
    output logic [23:0] req_addr,
    output logic [13:0] req_index,
    output logic req_is_bias,
    input  logic req_ready,

    // Bias words from ReadRouter
    input  logic bias_word_we,
    input  logic [1:0] bias_word_index,
    input  logic [63:0] bias_word_data,
    input  logic router_idle,

    // PostProcessor config writes
    output logic bias_wr_en,
    output logic [2:0] bias_addr,
    output logic signed [31:0] bias_data,
    output logic shift_wr_en,
    output logic [3:0] shift_data
);
    typedef enum logic [2:0] {
        IDLE, WB_MUL, WB_ADDR, READ_WEIGHTS, READ_BIAS, WAIT_WB, WRITE_BIAS, WRITE_SHIFT
    } state_t;
    state_t state;

    logic [6:0] group_latched;
    logic [13:0] idx;
    logic [23:0] rd_addr, w_off;
    logic [63:0] bias_word [0:3];
    logic shift_done;

    // Output Function Logic Based on States
    assign req_valid = (state == READ_WEIGHTS) || (state == READ_BIAS);
    assign req_addr = rd_addr;
    assign req_index = idx;
    assign req_is_bias = (state == READ_BIAS);
    assign bias_wr_en = (state == WRITE_BIAS);
    assign bias_addr = idx[2:0];
    // Filter 2i is in bits [31:0] of bias word i, filter 2i+1 in bits [63:32]
    assign bias_data = idx[0] ? bias_word[idx[2:1]][63:32] : bias_word[idx[2:1]][31:0];
    assign shift_wr_en = (state == WRITE_SHIFT);
    assign shift_data = shift;
    assign done = shift_done;

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            group_latched <= 0;
            idx <= 0;
            rd_addr <= 0;
            w_off <= 0;
            shift_done <= 0;
        end else begin
            shift_done <= 0;
            case (state)
                IDLE: begin
                    // data path
                    if (start) group_latched <= group;

                    // state transitions
                    if (start) state <= WB_MUL;
                end
                WB_MUL: begin
                    // data path, group offset multiply gets its own clock
                    w_off <= group_latched * k_words;

                    // state transitions
                    state <= WB_ADDR;
                end
                WB_ADDR: begin
                    // data path
                    rd_addr <= w_base + w_off;
                    idx <= 0;

                    // state transitions
                    state <= READ_WEIGHTS;
                end
                READ_WEIGHTS: begin
                    // data path, weight word k goes to weight buffer address k
                    if (req_ready && idx == k_words - 1'b1) begin
                        rd_addr <= b_base + {15'b0, group_latched, 2'b00};
                        idx <= 0;
                    end else if (req_ready) begin
                        rd_addr <= rd_addr + 1'b1;
                        idx <= idx + 1'b1;
                    end

                    // state transitions
                    if (req_ready && idx == k_words - 1'b1) state <= READ_BIAS;
                end
                READ_BIAS: begin
                    // data path, 4 words of 2 biases each
                    if (req_ready) begin
                        rd_addr <= rd_addr + 1'b1;
                        idx <= idx + 1'b1;
                    end

                    // state transitions
                    if (req_ready && idx == 14'd3) state <= WAIT_WB;
                end
                WAIT_WB: begin
                    // data path
                    idx <= 0;

                    // state transitions, every weight and bias word has landed
                    if (router_idle) state <= WRITE_BIAS;
                end
                WRITE_BIAS: begin
                    // data path, one bias per clock
                    idx <= idx + 1'b1;

                    // state transitions
                    if (idx == 14'd7) state <= WRITE_SHIFT;
                end
                WRITE_SHIFT: begin
                    // data path
                    shift_done <= 1;

                    // state transitions
                    state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

    // Bias words land here from ReadRouter
    always_ff @(posedge clk) begin
        if (bias_word_we) bias_word[bias_word_index] <= bias_word_data;
    end

endmodule
