`timescale 1ns / 1ps

// PoolEngine: 2x2 max pool of an int8 feature map, DDR to DDR, in planar CHW layout
// word(y, xb, c) = base + (c*H+y)*padded_row_words + xb, lane l = pixel x = 8xb + l.
// Stride 2: output floor(H/2) x floor(W/2); output block xb reads input blocks 2xb, 2xb+1 of
// rows 2y, 2y+1. Stride 1: output H x W; reads blocks xb, xb+1 of rows y, y+1, with the
// bottom row and right column padded with -128. Lane math is in PoolWordMax.
// Inputs: config latched on layer_start (x_in = W, y_in = H, d_in = C, stride, bases).
// Outputs: layer_done (held until layer_ack, also high on error), layer_error on a bad config.
// Uses one memory port: up to 4 reads per output word, issued back to back, then one write.
// Timing: per output word, up to 4 accepted reads + read latency + 2 clocks; 3 address setup clocks per block.

module PoolEngine (
    input  logic clk, rst,

    // Layer configs: x_in = W, y_in = H, d_in = C (channels)
    input  logic [8:0] x_in,
    input  logic [8:0] y_in,
    input  logic [10:0] d_in,
    input  logic [1:0] pool_stride,
    input  logic [23:0] in_base, out_base,

    // Start and handshake signals
    input  logic layer_start,
    input  logic layer_ack,
    output logic layer_done,
    output logic layer_error,

    //-------------------------------------------//

    // Memory port, 8-byte words
    output logic m_req_valid, m_req_we,
    output logic [23:0] m_req_addr,
    output logic [63:0] m_req_wdata,
    input  logic m_req_ready,
    input  logic m_rsp_valid,
    input  logic [63:0] m_rsp_rdata
);
    typedef enum logic [3:0] {
        IDLE, CONFIG, BLOCK_SETUP, BLOCK_OFFSET, BLOCK_ADDR,
        ISSUE_READS, WAIT_READS, WRITE_WORD, DONE, ERROR
    } state_t;
    state_t state;

    logic [8:0] x_in_latched, y_in_latched;
    logic [10:0] d_in_latched;
    logic [1:0] pool_stride_latched;
    logic [23:0] in_base_latched, out_base_latched;

    // Loop counters and per-block address and lane information
    logic [8:0] y;
    logic [5:0] xb;
    logic [10:0] c;
    logic [1:0] k;              // read slot being issued: 0 a, 1 b, 2 c, 3 d
    logic [2:0] rsp_count;      // responses received for this output word
    logic [17:0] row_words;     // words per input row, rounded up to 16 bytes
    logic [6:0] out_row_words;
    logic [19:0] out_row_index;
    logic [23:0] out_word_offset;
    logic [23:0] block_pos;
    logic [23:0] cur, out_ptr;
    logic row1_valid;
    logic [3:0] lanes0, lanes1, lanes_out;
    logic [63:0] word_a, word_b, word_c, word_d, pooled;

    // Derived sizes
    wire stride2_latched = (pool_stride_latched == 2'd2);
    wire [6:0] xb_in = {1'b0, x_in_latched[8:3]} + {6'b0, (x_in_latched[2:0] != 0)};
    wire [8:0] w_out = stride2_latched ? {1'b0, x_in_latched[8:1]} : x_in_latched;
    wire [8:0] h_out = stride2_latched ? {1'b0, y_in_latched[8:1]} : y_in_latched;
    wire [5:0] xb_out_last = 6'((w_out - 9'd1) >> 3);
    wire config_ok = (x_in_latched != 0) && (y_in_latched != 0) && (d_in_latched != 0) &&
                     (pool_stride_latched == 2'd1 ||
                      (stride2_latched && x_in_latched >= 2 && y_in_latched >= 2));

    // First input row and block of this output block
    wire [9:0] r0 = stride2_latched ? {y, 1'b0} : {1'b0, y};
    wire [6:0] b0 = stride2_latched ? {xb, 1'b0} : {1'b0, xb};
    wire [9:0] b0_x = {b0, 3'b000};            // first pixel of block b0
    wire b1_valid = ({1'b0, b0} + 8'd1 < {1'b0, xb_in});
    wire [9:0] left0 = {1'b0, x_in_latched} - b0_x;
    wire [9:0] left1 = {1'b0, x_in_latched} - b0_x - 10'd8;
    wire [9:0] left_out = {1'b0, w_out} - {1'b0, xb, 3'b000};

    // Read slots present for this word: a always, b if row r1 exists, c if block b1 exists
    logic slot_valid;
    logic [23:0] slot_addr;
    logic [2:0] needed;
    always_comb begin
        case (k)
            2'd0: slot_valid = 1;
            2'd1: slot_valid = row1_valid;
            2'd2: slot_valid = (lanes1 != 0);
            default: slot_valid = row1_valid && (lanes1 != 0);
        endcase
        case (k)
            2'd0: slot_addr = cur;
            2'd1: slot_addr = cur + {6'b0, row_words};
            2'd2: slot_addr = cur + 24'd1;
            default: slot_addr = cur + {6'b0, row_words} + 24'd1;
        endcase
        needed = 3'd1 + {2'b0, row1_valid} + {2'b0, (lanes1 != 0)} +
                 {2'b0, row1_valid && (lanes1 != 0)};
    end

    // Output Function Logic Based on States
    assign layer_done = (state == DONE) || (state == ERROR);
    assign layer_error = (state == ERROR);
    assign m_req_we = (state == WRITE_WORD);
    assign m_req_valid = ((state == ISSUE_READS) && slot_valid) || (state == WRITE_WORD);
    assign m_req_addr = m_req_we ? out_ptr : slot_addr;
    assign m_req_wdata = pooled;

    PoolWordMax word_max (
        .stride2(stride2_latched), .word_a(word_a), .word_b(word_b), .word_c(word_c),
        .word_d(word_d), .lanes0(lanes0), .lanes1(lanes1), .row1_valid(row1_valid),
        .lanes_out(lanes_out), .word_out(pooled)
    );

    // Repetitive task of latching inputs at the start of a layer
    task automatic start_new_layer();
        x_in_latched <= x_in;
        y_in_latched <= y_in;
        d_in_latched <= d_in;
        pool_stride_latched <= pool_stride;
        in_base_latched <= in_base;
        out_base_latched <= out_base;
    endtask

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            x_in_latched <= 0;
            y_in_latched <= 0;
            d_in_latched <= 0;
            pool_stride_latched <= 0;
            in_base_latched <= 0;
            out_base_latched <= 0;
            y <= 0;
            xb <= 0;
            c <= 0;
            k <= 0;
            rsp_count <= 0;
            row_words <= 0;
            out_row_words <= 0;
            out_row_index <= 0;
            out_word_offset <= 0;
            block_pos <= 0;
            cur <= 0;
            out_ptr <= 0;
            row1_valid <= 0;
            lanes0 <= 0;
            lanes1 <= 0;
            lanes_out <= 0;
            word_a <= 0;
            word_b <= 0;
            word_c <= 0;
            word_d <= 0;
        end else begin
            // Read responses arrive in issue order: a, then b, c, d for the slots present
            if (m_rsp_valid) begin
                rsp_count <= rsp_count + 1'b1;
                case (rsp_count)
                    3'd0: word_a <= m_rsp_rdata;
                    3'd1: begin
                        if (row1_valid) word_b <= m_rsp_rdata;
                        else word_c <= m_rsp_rdata;
                    end
                    3'd2: word_c <= m_rsp_rdata;
                    default: word_d <= m_rsp_rdata;
                endcase
            end
            case (state)
                IDLE: begin
                    // data path
                    if (layer_start) start_new_layer();

                    // state transitions
                    if (layer_start) state <= CONFIG;
                end
                CONFIG: begin
                    // data path
                    // Two 8-byte words per 16-byte aligned row segment.
                    out_row_words <= {w_out[8:4], 1'b0} + ((|w_out[3:0]) ? 7'd2 : 7'd0);
                    row_words <= (({9'd0,x_in_latched} + 15) >> 4) << 1;
                    y <= 0;
                    xb <= 0;
                    c <= 0;
                    out_ptr <= out_base_latched;

                    // state transitions
                    if (config_ok) state <= BLOCK_SETUP;
                    else state <= ERROR;
                end
                BLOCK_SETUP: begin
                    // data path, first half of the address multiply and lane counts
                    out_row_index <= c * h_out + y;
                    block_pos <= (c * y_in_latched + r0) * row_words + b0;
                    row1_valid <= (r0 + 10'd1 < {1'b0, y_in_latched});
                    if (left0 > 10'd8) lanes0 <= 4'd8;
                    else lanes0 <= left0[3:0];
                    if (!b1_valid) lanes1 <= 4'd0;
                    else if (left1 > 10'd8) lanes1 <= 4'd8;
                    else lanes1 <= left1[3:0];
                    if (left_out > 10'd8) lanes_out <= 4'd8;
                    else lanes_out <= left_out[3:0];

                    // state transitions
                    state <= BLOCK_OFFSET;
                end
                BLOCK_OFFSET: begin
                    out_word_offset <= out_row_index * out_row_words;
                    state <= BLOCK_ADDR;
                end
                BLOCK_ADDR: begin
                    // data path, word of (r0, b0, channel 0)
                    cur <= in_base_latched + block_pos;
                    out_ptr <= out_base_latched + out_word_offset + xb;
                    k <= 0;

                    // state transitions
                    state <= ISSUE_READS;
                end
                ISSUE_READS: begin
                    // data path, absent slots are skipped without a request
                    if (!slot_valid || m_req_ready) k <= k + 1'b1;

                    // state transitions
                    if (k == 2'd3 && (!slot_valid || m_req_ready)) state <= WAIT_READS;
                end
                WAIT_READS: begin
                    // state transitions, all of this word's reads have returned
                    if (rsp_count == needed) state <= WRITE_WORD;
                end
                WRITE_WORD: begin
                    // data path, output words are written in layout order
                    if (m_req_ready) begin
                        rsp_count <= 0;
                        k <= 0;
                        if (xb != xb_out_last) xb <= xb + 1'b1;
                        else begin
                            xb <= 0;
                            if (y != h_out - 1'b1) y <= y + 1'b1;
                            else begin
                                y <= 0;
                                c <= c + 1'b1;
                            end
                        end
                    end

                    // state transitions
                    if (m_req_ready) begin
                        if (c != d_in_latched - 1'b1 || xb != xb_out_last || y != h_out - 1'b1) state <= BLOCK_SETUP;
                        else state <= DONE;
                    end
                end
                DONE, ERROR: begin
                    // data path, a new layer may start in the same clock as the ack
                    if (layer_ack && layer_start) start_new_layer();

                    // state transitions, layer_done holds until layer_ack
                    if (layer_ack && layer_start) state <= CONFIG;
                    else if (layer_ack) state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule

