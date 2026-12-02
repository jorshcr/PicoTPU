`timescale 1ns/1ps
// Feed one rectangular raster and compare every captured word, including padding.
module FrameSizeCase #(parameter int N=0)(output logic passed);
    localparam int W=8, H=5, SIDE=N==0 ? W : N, ROWS=N==0 ? H : N;
    bit pclk, rst=1, arm, cam_vsync, cam_href;
    logic [7:0] cam_data;
    wire done_toggle, overflow, short_frame, fifo_push;
    wire [63:0] fifo_data;
    int words;
    always #5 pclk=!pclk;
    Ov7670FrameGrab #(.WIDTH(W), .HEIGHT(H), .FRAME_SIZE(N)) dut (.fifo_full(1'b0), .*);
    always @(posedge pclk) if (fifo_push) begin
        for (int lane=0; lane<4; lane++) begin
            int i, expected;
            i=4*words+lane;
            expected=i<SIDE*ROWS ? 256*(i/SIDE)+(i%SIDE)+1 : 0;
            if (fifo_data[16*lane+:16] !== expected[15:0]) $fatal(1,"N=%0d pixel %0d",N,i);
        end
        words++;
    end
    initial begin
        repeat(3) @(negedge pclk);
        rst=0; arm=1; @(negedge pclk); arm=0;
        cam_vsync=1; @(negedge pclk); cam_vsync=0;
        repeat(3) @(negedge pclk);
        for(int y=0;y<H;y++) begin
            for(int x=0;x<W;x++) begin
                cam_href=1; cam_data=y; @(negedge pclk);
                cam_data=x+1; @(negedge pclk);
            end
            cam_href=0; repeat(2) @(negedge pclk);
        end
        repeat(10) @(negedge pclk);
        if(!done_toggle || overflow || short_frame || words!=(SIDE*ROWS+3)/4) $fatal;
        passed=1;
    end
endmodule
module FrameSize_tb;
    wire [3:0] passed;
    FrameSizeCase #(0) full_frame(passed[0]);
    FrameSizeCase #(1) single_pixel(passed[1]);
    FrameSizeCase #(3) odd_square(passed[2]);
    FrameSizeCase #(4) even_square(passed[3]);
    initial begin wait(&passed); $display("PASS default raster and 1x1, 3x3, 4x4 crops"); $finish; end
    initial begin #5000; $fatal(1,"timeout"); end
endmodule
