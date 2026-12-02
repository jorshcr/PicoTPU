`timescale 1ns/1ps
module Spatial_Window_Generator_tb;
    bit clk,rst,prepare,rows_ready,kernel_3x3,wr_en,tile_start;
    always #5 clk=!clk;
    logic [8:0] tile_x,tile_y,width,height;
    logic [10:0] channels,wr_word;
    logic [3:0] active_lanes;
    logic [1:0] row_slot[0:2],wr_slot,line_slot;
    wire [10:0] line_word[0:7];
    logic [63:0] wr_data;
    wire [63:0] line_data,input_word;
    wire prepare_ready,tile_ready,last_read,line_rd_en,buffer_rd_en,feed_valid;
    wire [13:0] buffer_addr;
    logic [13:0] k;
    Spatial_Window_Generator gen_i(.*);
    Line_Buffer mem(.rd_en(line_rd_en),.rd_slot(line_slot),.rd_word(line_word),.rd_data(line_data),.*);
    Tile_Controller ctrl(.clk,.rst,.k,.rows(active_lanes),.cols(4'd8),.tile_start,
        .tile_ack(1'b0),.post_process_done(1'b0),.buffer_rd_en,.buffer_addr,.feed_valid);
    function automatic byte pixel(int y,x,c);
        if(y<0 || y>=height || x<0 || x>=width) return 0;
        return (x*47+y*71+c*31+(c>>8))%256;
    endfunction
    task automatic run_tile(int w,d,x,y,s);
        int stride,n,tap,cy,cx;
        @(negedge clk); rst=1;
        @(negedge clk); rst=0;
        width=w;height=13;channels=d;tile_x=x;tile_y=y;kernel_3x3=(s==3);
        active_lanes=(w-x<8)?w-x:8; k=d*s*s;stride=(w+7)/8;
        for(int r=0;r<s;r++) begin
            row_slot[r]=(r+1)%3;
            for(int c=0;c<d;c++) for(int j=0;j<stride;j++) begin
                wr_en=1;wr_slot=row_slot[r];wr_word=c*stride+j;
                for(int b=0;b<8;b++) wr_data[8*b+:8]=pixel(y+r-s/2,8*j+b,c);
                @(negedge clk);
            end
        end
        wr_en=0;prepare=1;
        @(negedge clk);prepare=0;
        repeat(2) begin @(negedge clk); if(tile_ready) $fatal; end
        rows_ready=1; @(negedge clk); rows_ready=0;
        if(!tile_ready) $fatal;
        tile_start=1; @(negedge clk);tile_start=0;
        wait(feed_valid); @(negedge clk);
        for(n=0;n<k;n++) begin
            if(!feed_valid) $fatal;
            tap=n%(s*s);cy=y+tap/s-s/2;cx=x+tap%s-s/2;
            for(int b=0;b<8;b++)
                if(input_word[8*b+:8] !== ((b<active_lanes)?pixel(cy,cx+b,n/(s*s)):8'd0))
                    $fatal(1,"Mismatch at word %0d lane %0d",n,b);
            @(negedge clk);
        end
        if(feed_valid || !prepare_ready) $fatal;
        $display("PASS w=%0d depth=%0d x=%0d y=%0d kernel=%0d feed=%0d",w,d,x,y,s,k);
    endtask
    initial begin
        run_tile(416,3,0,0,3);run_tile(416,3,8,6,3);run_tile(416,3,408,12,3);
        run_tile(13,1024,0,6,3);run_tile(13,1024,8,12,3);
        run_tile(13,512,8,6,1);run_tile(1,1,0,0,1);
        $finish;
    end
    initial #2000000 $fatal(1,"Timeout");
endmodule
