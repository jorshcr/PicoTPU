`timescale 1ns/1ps
module LayerMapAddress_tb;
    bit clk, rst, layer_start, layer_ack, first_layer;
    always #5 clk = !clk;
    logic [8:0] x_in,y_in,x_out,y_out,input_row;
    logic [10:0] input_channel;
    logic [26:0] input_map_base,output_map_base;
    wire [26:0] first_byte,channel_stride,input_row_byte;
    wire [27:0] input_row_bytes;
    wire [3:0] positions,filters;
    wire layer_done,load_weight,load_input,write_tile;
    Layer_Controller dut(.clk,.rst,.layer_start,.layer_ack,.first_layer,.window_ready(1'b1),
        .x_in,.y_in,.x_out,.y_out,.d_in(11'd3),.d_out(11'd10),
        .input_map_base,.output_map_base,.input_channel,.input_row,
        .first_byte,.channel_stride,.input_row_byte,.input_row_bytes,.positions,.filters,
        .layer_done,.load_weight,.load_input,.write_tile,.tile_done(1'b1),
        .weight_load_done(load_weight),.input_load_done(load_input),.tile_write_done(write_tile));

    task automatic run_layer(bit first_image,int width,height);
        int stride,base,expected;
        first_layer=first_image; x_in=width; y_in=height; x_out=19; y_out=3;
        input_map_base='h1200000; output_map_base='h1400000;
        stride=16*((width+15)/16);
        base=first_image ? 'h1000000 : input_map_base;
        layer_start=1; @(negedge clk); layer_start=0;
        // Live layer inputs may change after B accepts the command.
        input_map_base=0;output_map_base=0;
        for(int c=0;c<3;c++) begin
            input_channel=c; input_row=height-1; #1;
            if(input_row_byte !== base+(c*height+height-1)*stride ||
               input_row_bytes !== stride) $fatal(1,"input descriptor");
        end
        for(int c=0;c<10;c+=8) for(int y=0;y<3;y++) for(int x=0;x<19;x+=8) begin
            wait(write_tile); @(negedge clk);
            expected='h1400000+(c*3+y)*32+x;
            if(first_byte!==expected || channel_stride!==96 ||
               positions!==((x==16)?3:8) || filters!==((c==8)?2:8))
                $fatal(1,"output descriptor x=%d y=%d c=%d",x,y,c);
            wait(!write_tile);
        end
        wait(layer_done); @(negedge clk);layer_ack=1;@(negedge clk);layer_ack=0;
    endtask
    initial begin
        rst=1;repeat(4) @(negedge clk);rst=0;
        run_layer(1,416,416);run_layer(0,13,13);run_layer(0,511,511);
        $display("PASS planar layer addresses");$finish;
    end
    initial #100000 $fatal(1,"timeout");
endmodule
