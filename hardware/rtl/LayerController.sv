`timescale 1ns / 1ps

// LayerController (B): runs one convolution layer from DDR to DDR.
// Inputs: layer config (sizes, kernel, shift, activation, DDR base addresses) latched on
// layer_start; tile and op handshakes from ConvEngineTop and TransferEngine.
// Loop order: filter group g (outermost), output row y, x-block xb (innermost). LOAD_WB runs
// once per group; each tile is LOAD_INPUT, tile_start, wait tile_done, WRITE_TILE, tile ack.
// Outputs: layer_done (held until layer_ack), layer_error on a rejected config.
// Timing: per group, LOAD_WB plus H*XB tiles of (LOAD_INPUT + K + R + C + 12 + WRITE_TILE + 4).

module LayerController (
    input  logic clk, rst,

    // Top Level Input/Outputs to other Control
    // Layer configs: x_in = W, y_in = H, d_in = Cin, d_out = Cout (up to 1024 channels)
    input  logic [8:0] x_in,
    input  logic [8:0] y_in,
    input  logic [10:0] d_in,
    input  logic [10:0] d_out,
    input  logic k3, // 1 = 3x3 kernel, 0 = 1x1
    input  logic [3:0] shift,
    input  logic act,
    input  logic [23:0] in_base, out_base, w_base, b_base,

    // Start and handshake signals
    input  logic layer_start,
    input  logic layer_ack,
    output logic layer_done,
    output logic layer_error,

    //-------------------------------------------//

    // Tile control to ConvEngineTop
    input  logic start_ready, tile_done, config_error,
    output logic tile_start,
    output logic tile_out_ack,
    output logic [13:0] k_words,
    output logic [3:0] rows, cols,
    output logic activation_en,

    // Ops to TransferEngine
    input  logic op_done,
    output logic op_start,
    output logic [1:0] op_type,
    output logic [6:0] op_group,
    output logic [8:0] op_y,
    output logic [5:0] op_xb,

    // Latched layer config to TransferEngine
    output logic [8:0] cfg_height,
    output logic [6:0] cfg_x_blocks,
    output logic [10:0] cfg_cin, cfg_cout,
    output logic cfg_k3,
    output logic [3:0] cfg_shift,
    output logic [23:0] cfg_in_base, cfg_out_base, cfg_w_base, cfg_b_base
);
    typedef enum logic [3:0] {
        IDLE, CONFIG, LOAD_WEIGHT, PREP_TILE, START_TILE,
        WAIT_TILE, WRITE_TILE, ACK_TILE, DONE, ERROR
    } state_t;
    state_t state;

    localparam logic [1:0] OP_LOAD_WB = 2'd0;
    localparam logic [1:0] OP_LOAD_INPUT = 2'd1;
    localparam logic [1:0] OP_WRITE_TILE = 2'd2;

    logic [8:0] x_in_latched, y_in_latched;
    logic [10:0] d_in_latched, d_out_latched;
    logic k3_latched, act_latched;
    logic [3:0] shift_latched;
    logic [23:0] in_base_latched, out_base_latched, w_base_latched, b_base_latched;
    logic [6:0] x_blocks;
    logic [13:0] k_words_reg;

    // Loop counters: group/y/xb index the tile, filters_left/x_left size it
    logic [6:0] group;
    logic [8:0] y_pos;
    logic [5:0] xb;
    logic [10:0] filters_left;
    logic [8:0] x_left;

    // Next tile: more x-blocks in this row, more rows in this group, or more filter groups
    wire more_x = (x_left > 9'd8);
    wire more_y = (y_pos != y_in_latched - 1'b1);
    wire more_groups = (filters_left > 11'd8);

    // Cin*9 at 14 bits so 9*1024 = 9216 fits
    wire [13:0] cin_times_9 = {d_in_latched, 3'b000} + {3'b0, d_in_latched};
    wire config_ok = (x_in_latched != 0) && (y_in_latched != 0) &&
                     (d_in_latched != 0) && (d_in_latched <= 11'd1024) &&
                     (d_out_latched != 0) && (d_out_latched <= 11'd1024);

    // Output Function Logic Based on States
    assign layer_done = (state == DONE) || (state == ERROR);
    assign layer_error = (state == ERROR);
    assign tile_start = (state == START_TILE) && start_ready;
    assign tile_out_ack = (state == ACK_TILE);
    assign k_words = k_words_reg;
    assign rows = (x_left > 9'd8) ? 4'd8 : x_left[3:0];
    assign cols = (filters_left > 11'd8) ? 4'd8 : filters_left[3:0];
    assign activation_en = act_latched;
    assign op_group = group;
    assign op_y = y_pos;
    assign op_xb = xb;
    assign cfg_height = y_in_latched;
    assign cfg_x_blocks = x_blocks;
    assign cfg_cin = d_in_latched;
    assign cfg_cout = d_out_latched;
    assign cfg_k3 = k3_latched;
    assign cfg_shift = shift_latched;
    assign cfg_in_base = in_base_latched;
    assign cfg_out_base = out_base_latched;
    assign cfg_w_base = w_base_latched;
    assign cfg_b_base = b_base_latched;

    // Repetetive task of latching inputs at the start of a layer
    task automatic start_new_layer();
        x_in_latched <= x_in;
        y_in_latched <= y_in;
        d_in_latched <= d_in;
        d_out_latched <= d_out;
        k3_latched <= k3;
        act_latched <= act;
        shift_latched <= shift;
        in_base_latched <= in_base;
        out_base_latched <= out_base;
        w_base_latched <= w_base;
        b_base_latched <= b_base;
    endtask

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            op_start <= 0;
            op_type <= OP_LOAD_WB;
            x_in_latched <= 0;
            y_in_latched <= 0;
            d_in_latched <= 0;
            d_out_latched <= 0;
            k3_latched <= 0;
            act_latched <= 0;
            shift_latched <= 0;
            in_base_latched <= 0;
            out_base_latched <= 0;
            w_base_latched <= 0;
            b_base_latched <= 0;
            x_blocks <= 0;
            k_words_reg <= 0;
            group <= 0;
            y_pos <= 0;
            xb <= 0;
            filters_left <= 0;
            x_left <= 0;
        end else begin
            op_start <= 0;
            case (state)
                IDLE: begin
                    // data path
                    if (layer_start) start_new_layer();

                    // state transitions
                    if (layer_start) state <= CONFIG;
                end
                CONFIG: begin
                    // data path, derived sizes and first tile of group 0
                    x_blocks <= {1'b0, x_in_latched[8:3]} + {6'b0, (x_in_latched[2:0] != 0)};
                    if (k3_latched) k_words_reg <= cin_times_9;
                    else k_words_reg <= {3'b0, d_in_latched};
                    group <= 0;
                    y_pos <= 0;
                    xb <= 0;
                    filters_left <= d_out_latched;
                    x_left <= x_in_latched;
                    if (config_ok) begin
                        op_start <= 1;
                        op_type <= OP_LOAD_WB;
                    end

                    // state transitions
                    if (config_ok) state <= LOAD_WEIGHT;
                    else state <= ERROR;
                end
                LOAD_WEIGHT: begin
                    // data path, weights and biases of this group are in place
                    if (op_done) begin
                        op_start <= 1;
                        op_type <= OP_LOAD_INPUT;
                    end

                    // state transitions
                    if (op_done) state <= PREP_TILE;
                end
                PREP_TILE: begin
                    // state transitions, wait until inputs loaded
                    if (op_done) state <= START_TILE;
                end
                START_TILE: begin
                    // state transitions, single clock tile_start once the engine is ready
                    if (start_ready) state <= WAIT_TILE;
                end
                WAIT_TILE: begin
                    // data path
                    if (!config_error && tile_done) begin
                        op_start <= 1;
                        op_type <= OP_WRITE_TILE;
                    end

                    // state transitions, config_error is registered one clock after tile_start
                    if (config_error) state <= ERROR;
                    else if (tile_done) state <= WRITE_TILE;
                end
                WRITE_TILE: begin
                    // state transitions, outputs accepted by the memory port
                    if (op_done) state <= ACK_TILE;
                end
                ACK_TILE: begin
                    // data path, advance xb, then y, then group, and start the next load
                    if (more_x) begin
                        xb <= xb + 1'b1;
                        x_left <= x_left - 9'd8;
                        op_start <= 1;
                        op_type <= OP_LOAD_INPUT;
                    end else if (more_y) begin
                        y_pos <= y_pos + 1'b1;
                        xb <= 0;
                        x_left <= x_in_latched;
                        op_start <= 1;
                        op_type <= OP_LOAD_INPUT;
                    end else if (more_groups) begin
                        group <= group + 1'b1;
                        filters_left <= filters_left - 11'd8;
                        y_pos <= 0;
                        xb <= 0;
                        x_left <= x_in_latched;
                        op_start <= 1;
                        op_type <= OP_LOAD_WB;
                    end

                    // state transitions
                    if (more_x || more_y) state <= PREP_TILE;
                    else if (more_groups) state <= LOAD_WEIGHT;
                    else state <= DONE;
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
