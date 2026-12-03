`timescale 1ns / 1ps

// UartRx: 8N1 serial receiver, LSB first, clocks-per-bit as a parameter.
// Inputs: rx_pin (asynchronous, idle high), through a 2-flop synchronizer.
// Outputs: rx_data with a one-clock rx_valid per good byte; framing_error pulses instead
// when the stop bit is low.
// Baud: CLKS_PER_BIT = 27 at the 81.25 MHz ui_clk gives 3.009 Mbaud for a 3 Mbaud host,
// +0.31% error. Fallback 921600 baud: CLKS_PER_BIT = 88 gives 923295 baud, +0.18% error.
// Timing: the start bit is checked at mid-bit, data bits are sampled at mid-bit, and the
// receiver is ready for the next start bit half a bit after the stop bit sample.

module UartRx #(
    parameter int CLKS_PER_BIT = 27
) (
    input  logic clk, rst,
    input  logic rx_pin,
    output logic [7:0] rx_data,
    output logic rx_valid,
    output logic framing_error
);
    typedef enum logic [1:0] {IDLE, START_BIT, DATA_BITS, STOP_BIT} state_t;
    state_t state;

    logic rx_sync_0, rx_sync_1;
    logic [15:0] clk_count;
    logic [2:0] bit_index;
    logic [7:0] shift;

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            rx_sync_0 <= 1;
            rx_sync_1 <= 1;
            clk_count <= 0;
            bit_index <= 0;
            shift <= 0;
            rx_data <= 0;
            rx_valid <= 0;
            framing_error <= 0;
        end else begin
            // Two-flop synchronizer for the asynchronous pin
            rx_sync_0 <= rx_pin;
            rx_sync_1 <= rx_sync_0;
            rx_valid <= 0;
            framing_error <= 0;
            case (state)
                IDLE: begin
                    // data path
                    clk_count <= 0;

                    // state transitions, falling edge of a start bit
                    if (!rx_sync_1) state <= START_BIT;
                end
                START_BIT: begin
                    // data path, middle of the start bit
                    if (clk_count == 16'((CLKS_PER_BIT - 1) / 2)) begin
                        clk_count <= 0;
                        bit_index <= 0;
                    end else begin
                        clk_count <= clk_count + 1'b1;
                    end

                    // state transitions, a high level at mid-bit was a glitch
                    if (clk_count == 16'((CLKS_PER_BIT - 1) / 2)) begin
                        if (!rx_sync_1) state <= DATA_BITS;
                        else state <= IDLE;
                    end
                end
                DATA_BITS: begin
                    // data path, one full bit time later is the middle of the next bit
                    if (clk_count == 16'(CLKS_PER_BIT - 1)) begin
                        clk_count <= 0;
                        shift <= {rx_sync_1, shift[7:1]};
                        bit_index <= bit_index + 1'b1;
                    end else begin
                        clk_count <= clk_count + 1'b1;
                    end

                    // state transitions
                    if (clk_count == 16'(CLKS_PER_BIT - 1) && bit_index == 3'd7) state <= STOP_BIT;
                end
                STOP_BIT: begin
                    // data path
                    if (clk_count == 16'(CLKS_PER_BIT - 1)) begin
                        rx_data <= shift;
                        rx_valid <= rx_sync_1;
                        framing_error <= !rx_sync_1;
                    end else begin
                        clk_count <= clk_count + 1'b1;
                    end

                    // state transitions
                    if (clk_count == 16'(CLKS_PER_BIT - 1)) state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
