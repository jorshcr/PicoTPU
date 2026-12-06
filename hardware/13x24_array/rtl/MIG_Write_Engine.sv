`timescale 1ns / 1ps

// DDR2 tile writer: packs INT8 results by output channel and acknowledges the final write.
// Layer_Memory_Interface asserts writing_tile on ui_clk after synchronizing the request.
// B holds the descriptor and engine result bank stable before the request
// through tile_write_done. A/B allocate destinations within one feature-map
// reservation and grant overwrite_safe only after all readers of those bytes
// (including future filter groups) are finished, or use a disjoint subrange.
module MIG_Write_Engine (
    input  logic ui_clk, rst,

    // Top Level Inputs/Outputs to other Control
    // Transfer request, destination permission and completion
    input  logic writing_tile, overwrite_safe,
    output logic transfer_complete,

    // First output byte and spacing between adjacent output channels, in bytes.
    // First byte includes the layer subrange, first channel, y and x offsets.
    // Each channel contributes 1..8 contiguous spatial positions on one row.
    input  logic [26:0] first_byte, channel_stride,
    input  logic [3:0] positions,
    input logic [4:0] filters,
    input  logic signed [7:0] results [0:12][0:23], // [position][filter]

    //-------------------------------------------//

    // MIG write data (ui_clk); a set mask bit preserves its DDR byte.
    input  logic init_calib_complete, app_wdf_rdy,
    output logic app_wdf_wren, app_wdf_end,
    output logic [127:0] app_wdf_data,
    output logic [15:0] app_wdf_mask,

    // MIG command port, selected by Layer_Memory_Interface while writing_tile is high
    input  logic app_rdy,
    output logic app_en,
    output logic [2:0] app_cmd,
    output logic [26:0] app_addr
);
    typedef enum logic [2:0] {IDLE, START_TILE, PACK, SEND_DATA, SEND_CMD, ACK} state_t;
    state_t state;

    // Tile traversal
    logic [26:0] channel_base, cursor;
    logic [4:0] filter_index;
    logic [3:0] position_index;

    // Snapshot the held descriptor when the synchronized request is accepted.
    typedef struct packed {
        logic [26:0] first_byte, channel_stride;
        logic [3:0] positions;
        logic [4:0] filters;
    } tile_descriptor_t;
    (* KEEP = "TRUE" *) tile_descriptor_t write_desc_ui;
    (* KEEP = "TRUE" *) logic signed [7:0] write_tile_ui [0:12][0:23];

    // Packing one 16-byte MIG beat
    logic [3:0] count;
    logic [4:0] space_left;
    logic [103:0] payload;
    logic [15:0] byte_en;

    always_comb begin
        space_left = 5'd16 - {1'b0,cursor[3:0]};
        count = write_desc_ui.positions - position_index;
        if (count > space_left) count = space_left[3:0];
        payload = 0;
        for (int p=0; p<13; p++)
            if (p < count) payload[8*p +: 8] = write_tile_ui[position_index+p][filter_index];
        byte_en = ((16'h1 << count) - 1'b1) << cursor[3:0];
    end

    // Output Function Logic Based on States
    assign app_cmd = 3'b000;
    assign app_wdf_wren = !rst && state == SEND_DATA;
    assign app_wdf_end = app_wdf_wren;
    assign app_en = !rst && state == SEND_CMD;
    assign transfer_complete = !rst && state == ACK;

    always_ff @(posedge ui_clk) begin
        if (rst) begin
            state <= IDLE;
        end else begin
            case (state)
                IDLE: begin
                    if (writing_tile && overwrite_safe && init_calib_complete) begin
                        write_tile_ui <= results;
                        write_desc_ui <= {first_byte, channel_stride, positions, filters};
                        state <= START_TILE;
                    end
                end
                START_TILE: begin
                    channel_base <= write_desc_ui.first_byte;
                    cursor <= write_desc_ui.first_byte;
                    filter_index <= 0;
                    position_index <= 0;
                    state <= PACK;
                end
                PACK: begin
                    // data path: align the beat and preserve neighboring DDR bytes
                    app_addr <= {1'b0, cursor[26:4], 3'b000}; // x16 MIG address
                    app_wdf_data <= {24'b0, payload} << (8 * cursor[3:0]);
                    app_wdf_mask <= ~byte_en;

                    // state transitions
                    state <= SEND_DATA;
                end
                SEND_DATA: begin
                    // state transitions: issue the command after MIG accepts its data
                    if (app_wdf_rdy) state <= SEND_CMD;
                end
                SEND_CMD: begin
                    if (app_rdy) begin
                        // data path: finish a split beat before advancing channels
                        if (position_index + count < write_desc_ui.positions) begin
                            cursor <= cursor + count;
                            position_index <= position_index + count;
                        end else if ({1'b0, filter_index} + 4'd1 < write_desc_ui.filters) begin
                            channel_base <= channel_base + write_desc_ui.channel_stride;
                            cursor <= channel_base + write_desc_ui.channel_stride;
                            filter_index <= filter_index + 1'b1;
                            position_index <= 0;
                        end

                        // state transitions
                        if (position_index + count < write_desc_ui.positions) state <= PACK;
                        else if ({1'b0, filter_index} + 4'd1 < write_desc_ui.filters) state <= PACK;
                        else state <= ACK;
                    end
                end
                ACK: begin
                    // state transitions: hold completion until the request drops
                    if (!writing_tile) state <= IDLE;
                end
            endcase
        end
    end
endmodule
