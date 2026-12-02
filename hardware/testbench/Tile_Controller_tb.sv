`timescale 1ns / 1ps
// TileController sequencing checks that ConvEngineTop_tb does not make:
// exact read-address sequence, FEED/DRAIN cycle counts, a full-depth K=9216
// tile, and that the controller stays idle while the receiver stalls.
// Ported from the former SystolicController_tb. Invalid-configuration
// rejection now lives in ConvEngineTop (accept_tile), not in this module.
module Tile_Controller_tb;
    logic clk = 0, rst = 1, tile_start = 0, tile_ack = 0;
    logic [13:0] k = 0;
    logic [3:0] rows = 0, cols = 0;
    logic post_process_done = 0;
    wire tile_done, start_ready, array_rst, array_en, feed_valid, buffer_rd_en;
    wire [13:0] buffer_addr;
    wire [7:0] post_lane_valid;
    wire [2:0] post_row_idx [0:7];
    wire post_last_diagonal;
    integer reads, feeds, drains, last_flags, ticks;
    Tile_Controller dut (.*);
    always #5 clk = ~clk;

    // Stand-in for PostProcessor: done follows the last diagonal by 5 stages.
    logic [4:0] post_pipe = 0;
    always @(posedge clk) begin
        post_pipe <= {post_pipe[3:0], post_last_diagonal && (|post_lane_valid)};
        post_process_done <= post_pipe[3];
    end

    task automatic run_tile(input integer kk, r, c);
        @(negedge clk);
        if (!start_ready) $fatal(1, "Not ready before tile");
        k = kk; rows = r; cols = c; tile_start = 1;
        @(negedge clk);
        tile_start = 0;
        reads = 0; feeds = 0; drains = 0; last_flags = 0; ticks = 0;
        // Values sampled at a negedge are the ones the next posedge acts on.
        while (!tile_done) begin
            if (buffer_rd_en) begin
                if (buffer_addr !== reads[13:0])
                    $fatal(1, "Read address %0d, expected %0d", buffer_addr, reads);
                reads++;
            end
            if (array_en && feed_valid) feeds++;
            if (array_en && !feed_valid) drains++;
            if (post_last_diagonal) last_flags++;
            ticks++;
            if (ticks > kk + 30) $fatal(1, "Controller timed out");
            @(negedge clk);
        end
        if (reads != kk || feeds != kk || drains != r+c-2 || last_flags != 1)
            $fatal(1, "Counts: reads=%0d feed=%0d drain=%0d last=%0d",
                   reads, feeds, drains, last_flags);
        // Receiver stalls: controller must hold done and stop all activity.
        repeat (3) begin
            @(negedge clk);
            if (!tile_done || start_ready || array_en || buffer_rd_en || (|post_lane_valid))
                $fatal(1, "DONE did not hold while receiver stalled");
        end
        tile_ack = 1;
        @(negedge clk);
        tile_ack = 0;
        if (!start_ready || tile_done) $fatal(1, "Did not return to IDLE");
        $display("PASS K=%0d rows=%0d cols=%0d: feed=%0d drain=%0d", kk, r, c, feeds, drains);
    endtask

    initial begin
        repeat (2) @(negedge clk);
        rst = 0;
        run_tile(16, 8, 8);
        run_tile(27, 8, 3);
        run_tile(27, 1, 3);
        run_tile(1, 1, 1);
        run_tile(9216, 8, 8);
        $display("PASS: all TileController sequencing checks passed");
        $finish;
    end
endmodule
