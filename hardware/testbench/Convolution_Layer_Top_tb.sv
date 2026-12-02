`timescale 1ns/1ps
module Convolution_Layer_Top_tb;
    logic clk=0, ui_clk=0, rst=1, ui_rst=1, layer_start=0, layer_ack=0;
    always #5 clk=!clk;
    always #6.154 ui_clk=!ui_clk;
    logic kernel_3x3=1;
    wire layer_done, config_error, app_en, app_wdf_wren, app_wdf_end;
    wire [26:0] app_addr;
    wire [2:0] app_cmd;
    wire [15:0] app_wdf_mask;
    wire [127:0] app_wdf_data;
    logic [127:0] app_rd_data, pending_data;
    logic [15:0] pending_mask;
    logic app_rd_data_valid=0, pending=0;
    int tick=0, writes=0;
    wire app_rdy=tick%5!=0, app_wdf_rdy=tick%3!=0;
    localparam W=17,H=5,D=2,F=9,STRIDE=32,OUT=4096,WT=8192,BIAS=9216;
    logic [7:0] mem [0:10239];
    Convolution_Layer_Top dut (.width(9'(W)), .height(9'(H)), .d_in(11'(D)), .d_out(11'(F)),
        .input_map_base(27'd0), .output_map_base(27'(OUT)), .weight_base(27'(WT)),
        .bias_base(27'(BIAS)), .first_layer(1'b0), .activation_en(1'b0),
        .shift_data(4'd0), .init_calib_complete(1'b1), .overwrite_safe(1'b1), .*);
    always @(posedge ui_clk) begin
        tick <= tick+1;
        app_rd_data_valid <= 0;
        if (app_wdf_wren && app_wdf_rdy) begin
            if (pending || !app_wdf_end) $fatal;
            pending <= 1;
            pending_data <= app_wdf_data;
            pending_mask <= app_wdf_mask;
        end
        if (app_en && app_rdy) begin
            if (app_cmd==1) begin
                app_rd_data_valid <= 1;
                for (int i=0;i<16;i++) app_rd_data[8*i+:8] <= mem[2*app_addr+i];
            end else begin
                if (app_cmd!=0 || !pending) $fatal;
                pending <= 0;
                for (int i=0;i<16;i++) if (!pending_mask[i]) begin
                    mem[2*app_addr+i] <= pending_data[8*i+:8];
                    writes++;
                end
            end
        end
    end
    function automatic int pixel(int c,y,x);
        return (x+3*y+c)%7-3;
    endfunction
    function automatic int weight(int f,c,y,x);
        return (f+2*c+y+2*x)%5-2;
    endfunction
    task automatic run_layer(input int s);
        int sum, ix, iy, group_bytes;
        kernel_3x3=s==3;
        group_bytes=((8*D*s*s+15)/16)*16;
        foreach(mem[i]) mem[i]='ha5;
        for(int c=0;c<D;c++) for(int y=0;y<H;y++) for(int x=0;x<W;x++)
            mem[(c*H+y)*STRIDE+x]=pixel(c,y,x);
        for(int f=0;f<16;f++) begin
            for(int b=0;b<4;b++) mem[BIAS+4*f+b]=(f-4) >>> (8*b);
            for(int c=0;c<D;c++) for(int y=0;y<s;y++) for(int x=0;x<s;x++)
                mem[WT+(f/8)*group_bytes+8*((c*s+y)*s+x)+f%8]=weight(f,c,y,x);
        end
        writes=0;
        @(negedge clk); layer_start=1;
        @(negedge clk); layer_start=0;
        wait(layer_done);
        if (writes!=W*H*F) $fatal(1,"wrong byte count %d",writes);
        for(int f=0;f<F;f++) for(int y=0;y<H;y++) for(int x=0;x<STRIDE;x++) begin
            sum=f-4;
            for(int c=0;c<D;c++) for(int ky=0;ky<s;ky++) for(int kx=0;kx<s;kx++) begin
                ix=x+kx-s/2; iy=y+ky-s/2;
                if(ix>=0 && ix<W && iy>=0 && iy<H)
                    sum+=pixel(c,iy,ix)*weight(f,c,ky,kx);
            end
            if(x>=W) sum='ha5;
            if(mem[OUT+(f*H+y)*STRIDE+x] !== sum[7:0])
                $fatal(1,"s=%d f=%d y=%d x=%d expected %d got %d",s,f,y,x,sum,$signed(mem[OUT+(f*H+y)*STRIDE+x]));
        end
        @(negedge clk); layer_ack=1;
        @(negedge clk); layer_ack=0;
        $display("PASS %0dx%0d: %0d output bytes",s,s,writes);
    endtask
    initial begin
        repeat(16) @(negedge clk); rst=0; ui_rst=0;
        run_layer(3); run_layer(1); $finish;
    end
    initial begin #2000000; $fatal(1,"timeout"); end
endmodule
