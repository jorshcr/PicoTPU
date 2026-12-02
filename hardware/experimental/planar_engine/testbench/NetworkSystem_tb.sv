`timescale 1ns/1ps
module NetworkSystem_tb;
    logic clk=0, ui_clk=0, rst=1, ui_rst=1, layer_start=0, layer_ack=0;
    always #5 clk=!clk;
    always #6.154 ui_clk=!ui_clk;
    wire [26:0] app_addr;
    wire [2:0] app_cmd;
    wire [15:0] app_wdf_mask;
    wire [127:0] app_wdf_data;
    logic [127:0] app_rd_data, pending_data;
    logic [15:0] pending_mask;
    logic app_rd_data_valid=0, pending=0;
    int tick=0, writes=0;
    wire app_rdy=tick%5!=0, app_wdf_rdy=tick%3!=0;
    localparam W=17,H=5,D=2,F=2,STRIDE=32,OUT=4096,WT=8192,BIAS=9216;
    logic [7:0] mem [0:10239];

    logic net_start=0;
    wire net_done,net_error,step_done,app_en,app_wdf_wren,app_wdf_end;
    wire [4:0] step_index,error_step;
    inference_top #(.TABLE_FILE("../experimental/planar_engine/testbench/network_smoke.mem"),.NUM_STEPS(3)) dut
        (.init_calib_complete(1'b1), .*);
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
        return -90 + (c*13 + y*7 + x*11)%70;
    endfunction
    initial begin
        int expected, previous, steps;
        foreach(mem[i]) mem[i]=0;
        for(int c=0;c<2;c++)
            for(int y=0;y<H;y++)
                for(int x=0;x<W;x++) mem[(c*H+y)*32+x]=pixel(c,y,x);
        mem[WT]=1; mem[WT+9]=1; // 1x1 identity filters for two input channels
        repeat(16) @(negedge clk); rst=0; ui_rst=0;
        @(negedge clk); net_start=1;
        @(negedge clk); net_start=0; steps=0;
        while (!net_done) begin
            @(negedge clk);
            if(step_done) begin
                if(step_index!=steps) $fatal(1,"step order");
                steps++;
            end
        end
        if(net_error || steps!=3) $fatal(1,"network error step %0d", error_step);
        for(int c=0;c<2;c++) begin
            for(int y=0;y<H;y++) for(int x=0;x<W;x++)
                if($signed(mem[OUT+(c*H+y)*32+x])!=pixel(c,y,x)) $fatal(1,"conv mismatch c=%0d y=%0d x=%0d got=%0d expected=%0d",c,y,x,$signed(mem[OUT+(c*H+y)*32+x]),pixel(c,y,x));
            for(int y=0;y<2;y++) for(int x=0;x<8;x++) begin
                expected=-128;
                for(int dy=0;dy<2;dy++) for(int dx=0;dx<2;dx++)
                    if(pixel(c,2*y+dy,2*x+dx)>expected) expected=pixel(c,2*y+dy,2*x+dx);
                if($signed(mem[512+(c*2+y)*16+x])!=expected) $fatal(1,"stride 2 mismatch");
                previous=-128;
                for(int dy=0;dy<2 && y+dy<2;dy++) for(int dx=0;dx<2 && x+dx<8;dx++)
                    if($signed(mem[512+(c*2+y+dy)*16+x+dx])>previous)
                        previous=$signed(mem[512+(c*2+y+dy)*16+x+dx]);
                if($signed(mem[1024+(c*2+y)*16+x])!=previous) $fatal(1,"stride 1 mismatch");
            end
        end
        $display("PASS network: planar convolution, stride-2 and stride-1 pooling"); $finish;
    end
    initial begin #2000000; $fatal(1,"timeout"); end
endmodule

