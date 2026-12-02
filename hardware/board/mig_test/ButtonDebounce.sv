`timescale 1ns / 1ps

// ButtonDebounce: synchronizes a push button to clk and passes a new level only after it has
// been stable for 2^20 clocks (12.9 ms at 81.25 MHz).
// Inputs: raw button (asynchronous). Outputs: pressed, the debounced level.
// Timing: 2 clocks of synchronizer plus 2^20 stable clocks per change.

module ButtonDebounce (
    input  logic clk, rst,
    input  logic button,
    output logic pressed
);
    logic sync_0, sync_1;
    logic [19:0] stable_count;

    always_ff @(posedge clk) begin
        if (rst) begin
            sync_0 <= 0;
            sync_1 <= 0;
            stable_count <= 0;
            pressed <= 0;
        end else begin
            // Two-flop synchronizer for the asynchronous pin
            sync_0 <= button;
            sync_1 <= sync_0;
            // Count clocks the synchronized level differs from the output; any bounce restarts it
            if (sync_1 == pressed) begin
                stable_count <= 0;
            end else if (stable_count == 20'hFFFFF) begin
                stable_count <= 0;
                pressed <= sync_1;
            end else begin
                stable_count <= stable_count + 1'b1;
            end
        end
    end

endmodule
