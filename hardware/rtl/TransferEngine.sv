`timescale 1ns / 1ps

// TransferEngine: moves data between DDR (8-byte-word memory port) and the convolution engine.
// Ops, started by an op_start pulse and finished by an op_done pulse:
//   LOAD_WB(g): weights of group g into the weight buffer, its biases and the layer shift
//   into the PostProcessor, run by WeightBiasLoader.
//   LOAD_INPUT(y, xb): im2col input tile into the input buffer, run by InputTileLoader.
//   WRITE_TILE(y, xb, g): word {results[7][c] .. results[0][c]} for each active column c to
//   out_base + (y*XB + xb)*Cout + 8g + c.
// Read data is routed by ReadRouter, which keeps at most 15 reads in flight.
// Timing: op time of the active loader plus 2 clocks; WRITE_TILE is 5 clocks plus one
// accepted write per active column.

module TransferEngine (
    input  logic clk, rst,

    // Op control from LayerController
    input  logic op_start,
    input  logic [1:0] op_type,
    input  logic [6:0] op_group,
    input  logic [8:0] op_y,
    input  logic [5:0] op_xb,
    input  logic [3:0] op_cols,
    output logic op_done, busy,

    // Layer config from LayerController
    input  logic [8:0] height,
    input  logic [6:0] x_blocks,
    input  logic [10:0] cin, cout,
    input  logic [13:0] k_words,
    input  logic k3,
    input  logic [3:0] shift,
    input  logic [23:0] in_base, out_base, w_base, b_base,

    //-------------------------------------------//

    // Memory port, 8-byte words
    output logic m_req_valid, m_req_we,
    output logic [23:0] m_req_addr,
    output logic [63:0] m_req_wdata,
    input  logic m_req_ready,
    input  logic m_rsp_valid,
    input  logic [63:0] m_rsp_rdata,

    // Buffer writes (registered)
    output logic wbuf_we, ibuf_we,
    output logic [13:0] wbuf_addr, ibuf_addr,
    output logic [63:0] wbuf_data, ibuf_data,

    // PostProcessor config and engine results
    output logic bias_wr_en,
    output logic [2:0] bias_addr,
    output logic signed [31:0] bias_data,
    output logic shift_wr_en,
    output logic [3:0] shift_data,
    input  logic signed [7:0] results [0:7][0:7]
);
    typedef enum logic [3:0] {
        IDLE, WB_START, WB_WAIT, INPUT_START, INPUT_WAIT,
        OUT_ROW, OUT_MUL, OUT_ADDR, WRITE_OUTPUT, DONE
    } state_t;
    state_t state;

    localparam logic [1:0] OP_LOAD_WB = 2'd0;
    localparam logic [1:0] OP_LOAD_INPUT = 2'd1;
    localparam logic [1:0] OP_WRITE_TILE = 2'd2;
    localparam logic [1:0] DEST_WEIGHT = 2'd0;
    localparam logic [1:0] DEST_BIAS = 2'd1;
    localparam logic [1:0] DEST_STAGE = 2'd2;

    logic [6:0] group_latched;
    logic [8:0] y_latched;
    logic [5:0] xb_latched;
    logic [3:0] cols_latched;
    logic [3:0] col;
    logic [15:0] tile_pos;
    logic [23:0] out_off, wr_addr;
    logic [63:0] out_word;

    // Read routing and the two loaders
    logic can_issue, router_idle, route_valid;
    logic [1:0] route_dest, route_block;
    logic [13:0] route_index;
    logic [63:0] route_data;
    logic wb_req_valid, wb_req_is_bias, wb_done;
    logic [23:0] wb_req_addr;
    logic [13:0] wb_req_index;
    logic ld_req_valid, ld_done;
    logic [23:0] ld_req_addr;
    logic [1:0] ld_req_block;
    logic [13:0] ld_req_index;
    logic [1:0] read_dest;
    logic [13:0] read_index;
    wire loading_wb = (state == WB_WAIT);
    wire loading_input = (state == INPUT_WAIT);

    // Output Function Logic Based on States
    assign busy = (state != IDLE);
    assign op_done = (state == DONE);
    assign m_req_we = (state == WRITE_OUTPUT);
    assign m_req_wdata = out_word;
    assign wbuf_we = route_valid && (route_dest == DEST_WEIGHT);
    assign wbuf_addr = route_index;
    assign wbuf_data = route_data;

    // Memory request source: weight/bias loader, input loader, or output writes
    always_comb begin
        if (loading_wb) begin
            m_req_valid = wb_req_valid && can_issue;
            m_req_addr = wb_req_addr;
            read_index = wb_req_index;
            if (wb_req_is_bias) read_dest = DEST_BIAS;
            else read_dest = DEST_WEIGHT;
        end else if (loading_input) begin
            m_req_valid = ld_req_valid && can_issue;
            m_req_addr = ld_req_addr;
            read_index = ld_req_index;
            read_dest = DEST_STAGE;
        end else begin
            m_req_valid = (state == WRITE_OUTPUT);
            m_req_addr = wr_addr;
            read_index = 0;
            read_dest = DEST_WEIGHT;
        end
    end

    // Output word for filter column col: lane r is output pixel 8xb + r
    always_comb begin
        for (int r = 0; r < 8; r++) out_word[8*r +: 8] = results[r][col[2:0]];
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            group_latched <= 0;
            y_latched <= 0;
            xb_latched <= 0;
            cols_latched <= 0;
            col <= 0;
            tile_pos <= 0;
            out_off <= 0;
            wr_addr <= 0;
        end else begin
            case (state)
                IDLE: begin
                    // data path
                    if (op_start) begin
                        group_latched <= op_group;
                        y_latched <= op_y;
                        xb_latched <= op_xb;
                        cols_latched <= op_cols;
                    end

                    // state transitions
                    if (op_start && op_type == OP_LOAD_WB) state <= WB_START;
                    else if (op_start && op_type == OP_LOAD_INPUT) state <= INPUT_START;
                    else if (op_start && op_type == OP_WRITE_TILE) state <= OUT_ROW;
                end
                WB_START: begin
                    // state transitions, loader sees start this clock
                    state <= WB_WAIT;
                end
                WB_WAIT: begin
                    // state transitions
                    if (wb_done) state <= DONE;
                end
                INPUT_START: begin
                    // state transitions, loader sees start this clock
                    state <= INPUT_WAIT;
                end
                INPUT_WAIT: begin
                    // state transitions
                    if (ld_done) state <= DONE;
                end
                OUT_ROW: begin
                    // data path, first half of the output address multiply
                    tile_pos <= y_latched * x_blocks + {10'b0, xb_latched};

                    // state transitions
                    state <= OUT_MUL;
                end
                OUT_MUL: begin
                    // data path, second half of the output address multiply
                    out_off <= tile_pos * cout;

                    // state transitions
                    state <= OUT_ADDR;
                end
                OUT_ADDR: begin
                    // data path, filter 8g + c of this tile
                    wr_addr <= out_base + out_off + {14'b0, group_latched, 3'b000};
                    col <= 0;

                    // state transitions
                    state <= WRITE_OUTPUT;
                end
                WRITE_OUTPUT: begin
                    // data path
                    if (m_req_ready) begin
                        wr_addr <= wr_addr + 1'b1;
                        col <= col + 1'b1;
                    end

                    // state transitions
                    if (m_req_ready && col == cols_latched - 1'b1) state <= DONE;
                end
                DONE: begin
                    // state transitions
                    state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

    // Tag every accepted read with its destination
    ReadRouter router (
        .clk(clk), .rst(rst),
        .push(m_req_valid && m_req_ready && !m_req_we),
        .push_dest(read_dest), .push_block(ld_req_block), .push_index(read_index),
        .can_issue(can_issue), .idle(router_idle),
        .m_rsp_valid(m_rsp_valid), .m_rsp_rdata(m_rsp_rdata),
        .wr_valid(route_valid), .wr_dest(route_dest), .wr_block(route_block),
        .wr_index(route_index), .wr_data(route_data)
    );

    WeightBiasLoader wb_loader (
        .clk(clk), .rst(rst),
        .start(state == WB_START), .group(group_latched), .done(wb_done),
        .k_words(k_words), .shift(shift), .w_base(w_base), .b_base(b_base),
        .req_valid(wb_req_valid), .req_addr(wb_req_addr), .req_index(wb_req_index),
        .req_is_bias(wb_req_is_bias), .req_ready(m_req_ready && can_issue && loading_wb),
        .bias_word_we(route_valid && route_dest == DEST_BIAS),
        .bias_word_index(route_index[1:0]), .bias_word_data(route_data),
        .router_idle(router_idle),
        .bias_wr_en(bias_wr_en), .bias_addr(bias_addr), .bias_data(bias_data),
        .shift_wr_en(shift_wr_en), .shift_data(shift_data)
    );

    InputTileLoader input_loader (
        .clk(clk), .rst(rst),
        .start(state == INPUT_START), .y(y_latched), .xb(xb_latched), .done(ld_done),
        .height(height), .x_blocks(x_blocks), .cin(cin), .k3(k3), .in_base(in_base),
        .req_valid(ld_req_valid), .req_addr(ld_req_addr), .req_block(ld_req_block),
        .req_index(ld_req_index), .req_ready(m_req_ready && can_issue && loading_input),
        .stage_we(route_valid && route_dest == DEST_STAGE), .stage_block(route_block),
        .stage_index(route_index[9:0]), .stage_data(route_data), .router_idle(router_idle),
        .ibuf_we(ibuf_we), .ibuf_addr(ibuf_addr), .ibuf_data(ibuf_data)
    );

endmodule
