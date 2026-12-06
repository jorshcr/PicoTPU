`timescale 1ns/1ps
module Full416_13x24;
bit clk,ui_clk,rst=1,ui_rst=1,net_start;
always #5 clk=!clk; always #6.154 ui_clk=!ui_clk;
wire net_done,net_error,step_done; wire [4:0] error_step,step_index;
wire app_en,app_wdf_wren,app_wdf_end; wire [2:0] app_cmd; wire [26:0] app_addr;
wire [127:0] app_wdf_data;wire [15:0] app_wdf_mask; bit [127:0] app_rd_data;bit app_rd_data_valid;
int tick=0,cycles=0;wire app_rdy=tick%5!=0,app_wdf_rdy=tick%3!=0;
inference_top #(.TABLE_FILE("table.mem")) dut(.init_calib_complete(1'b1),.*);
bit [127:0] mem[0:(1<<22)-1]; bit [143:0] queue_w[$],beat;int addr;
always @(posedge ui_clk) begin
 tick<=tick+1;app_rd_data_valid<=0;
 if(app_wdf_wren && app_wdf_rdy)queue_w.push_back({app_wdf_mask,app_wdf_data});
 if(app_en && app_rdy)begin
 addr=app_addr>>3;if(addr >= 4194304 || $isunknown(app_addr)) $fatal(1,"bad app_addr=%h idx=%h memsize=%d base=%h group=%h cmd=%h",app_addr,addr,$size(mem),dut.w_base,dut.convolution_layer.group_weight,app_cmd);
 if(app_cmd==1)begin app_rd_data<=mem[addr];app_rd_data_valid<=1;end
 else begin if(!queue_w.size())$fatal;beat=queue_w.pop_front();
 for(int j=0;j<16;j++)if(!beat[128+j])mem[addr][8*j+:8]=beat[8*j+:8];end end
end
int f,g,h,w,c,base,got,idx,step=0; byte unsigned gold[0:3000000];
initial begin
 $readmemh("ddr.hex",mem);f=$fopen("check.txt","r");repeat(20)@(negedge clk);rst=0;ui_rst=0;@(negedge clk);net_start=1;@(negedge clk);net_start=0;
 while(!net_done)begin @(negedge clk);cycles++;
 if(cycles%1000000==0)$display("progress step=%0d clk=%0d tile=%0d,%0d",step,cycles,dut.convolution_layer.tile_x,dut.convolution_layer.tile_y);
 if(cycles>1000000000)$fatal;
 if(step_done)begin
 if(step_index!=step || $fscanf(f,"%d %d %d %d",base,h,w,c)!=4)$fatal;
 g=$fopen($sformatf("step%0d.bin",step),"rb");if (!g) $fatal;got=$fread(gold,g,0,h*w*c);$fclose(g);if(got!=h*w*c)$fatal;
 for(int ch=0;ch<c;ch++)for(int y=0;y<h;y++)for(int x=0;x<w;x++)begin
 idx=base+(ch*h+y)*((w+15)/16*16)+x;
 if(mem[idx>>4][8*(idx%16)+:8]!==gold[(ch*h+y)*w+x])$fatal(1,"Step %d c,y,x %d %d %d actual=%h ref=%h",step,ch,y,x,mem[idx>>4][8*(idx%16)+:8],gold[(ch*h+y)*w+x]);
 end
 $display("PASS step %d cycles %d",step,cycles);step++;end end
 if(net_error||step!=15)$fatal; $display("PASS FULL 15 steps cycles=%d",cycles);$finish;end
endmodule
