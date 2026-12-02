`timescale 1ns/1ps
module CameraFrameWriter_tb;
    bit clk,rst=1,capture_active=1,frame_word_valid=0,upload_ready=0;
    always #5 clk=!clk;
    logic [23:0] frame_word_addr;
    logic [63:0] frame_word_data;
    wire frame_word_ready,idle,upload_valid;
    wire [26:0] upload_byte_addr;
    wire [127:0] upload_data;
    wire [15:0] upload_mask;
    CameraFrameWriter #(.FRAME_SIZE(16)) dut(.*);
    initial begin
        int address, expected, enabled;
        repeat(2) @(negedge clk); rst=0;
        for(int w=0;w<64;w++) begin
            frame_word_addr=w; frame_word_data=64'hffff_001f_07e0_f800;
            frame_word_valid=1; @(negedge clk); frame_word_valid=0;
            for(int phase=0;phase<4;phase++) begin
                address=phase==0 ? w*8 : 'h1000000+(phase-1)*256+w*4;
                repeat(2) @(negedge clk);
                if(!upload_valid || upload_byte_addr!=(address & ~15)) $fatal;
                enabled=phase==0 ? 8 : 4;
                for(int i=0;i<16;i++) begin
                    int lane;
                    lane=i-(address%16);
                    if(upload_mask[i] !== (lane<0 || lane>=enabled)) $fatal;
                    if(lane>=0 && lane<enabled) begin
                        expected=phase==0 ? frame_word_data[8*lane+:8] :
                                 (lane==3 || lane==phase-1 ? 64 : 0);
                        if(upload_data[8*i+:8] !== expected[7:0]) $fatal;
                    end
                end
                upload_ready=1; @(negedge clk); upload_ready=0;
            end
        end
        if(!idle) $fatal;
        $display("PASS capture raw and planar words under stalls"); $finish;
    end
endmodule
