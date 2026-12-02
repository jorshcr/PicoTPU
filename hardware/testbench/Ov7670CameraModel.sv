`timescale 1ns / 1ps

// Ov7670CameraModel (simulation only): OV7670 bus in RGB565 with the datasheet VGA frame timing
// used by Ov7670Capture_tb (2 PCLK per pixel time tP): a line is 784 tP with HREF high for
// 640 tP; VSYNC is high for 3 lines, the first HREF line starts 17 lines after VSYNC ends and
// 10 blank lines follow the last; 510 lines per frame. Data changes on the PCLK falling edge.
// Every frame is the same: pixel (y, x) = {(y ^ (x >> 2)) & 255, (x + 3y) & 255}, first byte
// then second byte (gen_system_tests.py camera_frame()).
// PCLK runs from time 0 with half period PCLK_HALF_NS; frames counts frames started.

module Ov7670CameraModel #(
    parameter real PCLK_HALF_NS = 5.0
) (
    output logic pclk = 0,
    output logic vsync = 0,
    output logic href = 0,
    output logic [7:0] data = 0
);
    localparam int LINE_PCLK = 1568, HREF_PCLK = 1280;
    localparam int VSYNC_LINES = 3, BACK_LINES = 17, ACTIVE_LINES = 480, FRONT_LINES = 10;

    int frames = 0;

    always #(PCLK_HALF_NS) pclk = ~pclk;

    function automatic logic [15:0] pixel(input int y, input int x);
        return {8'(y) ^ 8'(x >> 2), 8'(x) + 8'(3 * y)};
    endfunction

    initial begin
        forever begin
            frames++;
            vsync = 1;
            repeat (VSYNC_LINES * LINE_PCLK) @(negedge pclk);
            vsync = 0;
            repeat (BACK_LINES * LINE_PCLK) @(negedge pclk);
            for (int y = 0; y < ACTIVE_LINES; y++) begin
                for (int b = 0; b < HREF_PCLK; b++) begin
                    logic [15:0] p;
                    @(negedge pclk);
                    p = pixel(y, b / 2);
                    href = 1;
                    data = (b % 2 == 0) ? p[15:8] : p[7:0];
                end
                @(negedge pclk);
                href = 0;
                data = 8'hXX;
                repeat (LINE_PCLK - HREF_PCLK - 1) @(negedge pclk);
            end
            repeat (FRONT_LINES * LINE_PCLK) @(negedge pclk);
        end
    end

endmodule
