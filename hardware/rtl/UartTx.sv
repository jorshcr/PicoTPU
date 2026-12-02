`timescale 1ns / 1ps

// UartTx: 8N1 serial transmitter, LSB first, clocks-per-bit as a parameter.
// Inputs: tx_data accepted when tx_valid and tx_ready are both high.
// Outputs: tx_pin (registered, idle high), tx_ready (idle).
// Baud: CLKS_PER_BIT = 27 at the 81.25 MHz ui_clk gives 3.009 Mbaud (+0.31% against 3 Mbaud);
// 88 gives 923295 baud (+0.18% against 921600).
// Timing: 10 * CLKS_PER_BIT clocks per byte; tx_ready returns the clock after the stop bit.

module UartTx #(
    parameter int CLKS_PER_BIT = 27
) (
    input  logic clk, rst,
    input  logic [7:0] tx_data,
    input  logic tx_valid,
    output logic tx_ready,
    output logic tx_pin
);
    typedef enum logic [1:0] {IDLE, START_BIT, DATA_BITS, STOP_BIT} state_t;
    state_t state;

    logic [15:0] clk_count;
    logic [2:0] bit_index;
    logic [7:0] shift;

    wire bit_done = (clk_count == 16'(CLKS_PER_BIT - 1));

    // Output Function Logic Based on States
    assign tx_ready = (state == IDLE);

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            clk_count <= 0;
            bit_index <= 0;
            shift <= 0;
            tx_pin <= 1;
        end else begin
            case (state)
                IDLE: begin
                    // data path
                    clk_count <= 0;
                    tx_pin <= 1;
                    if (tx_valid) begin
                        shift <= tx_data;
                        tx_pin <= 0;
                    end

                    // state transitions
                    if (tx_valid) state <= START_BIT;
                end
                START_BIT: begin
                    // data path, the start bit is on the pin, then the first data bit
                    if (bit_done) begin
                        clk_count <= 0;
                        bit_index <= 0;
                        tx_pin <= shift[0];
                    end else begin
                        clk_count <= clk_count + 1'b1;
                    end

                    // state transitions
                    if (bit_done) state <= DATA_BITS;
                end
                DATA_BITS: begin
                    // data path
                    if (bit_done) begin
                        clk_count <= 0;
                        bit_index <= bit_index + 1'b1;
                        shift <= {1'b0, shift[7:1]};
                        if (bit_index == 3'd7) tx_pin <= 1;
                        else tx_pin <= shift[1];
                    end else begin
                        clk_count <= clk_count + 1'b1;
                    end

                    // state transitions
                    if (bit_done && bit_index == 3'd7) state <= STOP_BIT;
                end
                STOP_BIT: begin
                    // data path
                    if (bit_done) clk_count <= 0;
                    else clk_count <= clk_count + 1'b1;

                    // state transitions
                    if (bit_done) state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
