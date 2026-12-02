`timescale 1ns / 1ps

module TransferEngine (
    input logic clk, rst,
    input logic load_weight, load_input, write_tile,
    output logic weight_load_done, input_load_done, tile_write_done,

    // Interface to the transfer datapath. Completion applies to the active operation.
    output logic loading_weights, loading_inputs, writing_tile,
    input logic transfer_complete
);
    typedef enum logic [1:0] {IDLE, LOAD_WEIGHT, LOAD_INPUT, WRITE_TILE} state_t;
    state_t state;

    assign loading_weights = !rst && state == LOAD_WEIGHT;
    assign loading_inputs = !rst && state == LOAD_INPUT;
    assign writing_tile = !rst && state == WRITE_TILE;
    assign weight_load_done = loading_weights && transfer_complete;
    assign input_load_done = loading_inputs && transfer_complete;
    assign tile_write_done = writing_tile && transfer_complete;

    always_ff @(posedge clk) begin
        if (rst) state <= IDLE;
        else begin
            case (state)
                IDLE: begin
                    // state transitions
                    if (load_weight) state <= LOAD_WEIGHT;
                    else if (load_input) state <= LOAD_INPUT;
                    else if (write_tile) state <= WRITE_TILE;
                end
                LOAD_WEIGHT, LOAD_INPUT, WRITE_TILE: begin
                    // state transitions
                    if (transfer_complete) state <= IDLE;
                end
            endcase
        end
    end
endmodule
