`timescale 1ns/1ps
module network_ddr_tb;
 bit clk,ui,rst=1,layer_start,layer_ack;
 always #5 clk=!clk; always #6.154 ui=!ui; // tCK=3077ps x4
 logic [8:0] w;logic [10:0] d,f;
 int kernel,mode,layer_number,im,om,tiles,nt,ow,tick,iwait,wwait,owait,base_weights;
 int spatial,x,y,filter0;
 always_comb begin
   nt=(w+7)/8;spatial=nt*w;
   x=8*(tiles%nt);y=(tiles/nt)%w;filter0=8*(tiles/spatial);
 end
 wire tile_start,tile_done,tile_out_ack,layer_done,load_weight,load_input,write_tile;
 wire weight_load_done,tile_write_done,te_input_done,writing_tile,loading_inputs;
 bit input_load_done,subreq,write_complete;
 logic [26:0] base_byte;logic [27:0] byte_count;
 wire [26:0] first_byte, input_row_byte,channel_stride;
 wire [27:0] input_row_bytes; wire [3:0] positions,filters;
 logic [10:0] input_channel;logic [8:0] input_row;
 LayerController b(.clk,.rst,.x_in(w),.y_in(w),.d_in(d),.x_out(w),.y_out(w),.d_out(f),
   .first_layer(layer_number==1),.input_map_base(im[26:0]),.output_map_base(om[26:0]),.*);
 wire last_diag;
 logic [4:0] post;
 always @(posedge clk) post<=rst?0:{post[3:0],last_diag};
 wire [13:0] k=d*kernel*kernel;
 TileController c(.clk,.rst,.k,.rows(positions),.cols(filters),.tile_start,
   .tile_ack(tile_out_ack),.tile_done,.post_last_diagonal(last_diag),.post_process_done(post[4]));
 wire init_calib_complete=1; wire app_rdy,app_rd_data_valid,row_valid,weight_wr_en;
 wire [127:0] app_rd_data,row_data;
 wire [4:0] row_bytes;
 bit upper;

 always @(posedge clk) if(rst) upper<=0; else if(row_valid) upper<=!upper;
 // Consume one 128-bit row beat over two 64-bit engine-side writes.
 wire row_accept=row_valid && upper;
 int wwords=0,rbytes=0;
 always @(posedge clk) begin
   if(weight_wr_en) wwords++;
   if(row_accept) rbytes+=row_bytes;
 end
 wire ren; wire [2:0] rcmd;wire [26:0] raddr;
 wire [26:0] descriptor_base=load_weight?base_weights+(filter0/8)*(((8*k+15)/16)*16):input_row_byte;
 wire [27:0] descriptor_size=load_weight?8*k:input_row_bytes;
 wire end_of_row;
 TransferEngine t(.clk(ui),.rst,.engine_clk(clk),.engine_rst(rst),
   .bias_base_byte(27'h4800000),.extra_rows(d-11'd1),
   .plane_stride_bytes(27'(w*input_row_bytes)),.base_byte(descriptor_base),.byte_count(descriptor_size),.load_weight,.load_input(subreq),
   .write_tile,.weight_load_done,.input_load_done(te_input_done),.tile_write_done,
   .writing_tile,.loading_inputs,.transfer_complete(write_complete),
   .init_calib_complete,.app_rdy,.app_en(ren),.app_cmd(rcmd),.app_addr(raddr),
   .app_rd_data_valid,.app_rd_data,.weight_wr_en,.row_valid,.row_ready(upper),
   .row_last(end_of_row),.row_bytes,.row_data,.tile_inputs_ready(1'b1));
 bit done_meta,done_engine;
 always @(posedge clk) begin done_meta<=te_input_done;done_engine<=done_meta;end
 int issued_in_batch=0, ends_in_batch=0;

 always @(posedge ui) begin
   if(!subreq) issued_in_batch=0;
   if(ren && app_rdy && loading_inputs) begin
     int n,expected;
     n=input_row_bytes/16;
     expected=descriptor_base+(issued_in_batch/n)*w*input_row_bytes+(issued_in_batch%n)*16;
     if(raddr*2!==expected) $fatal(1,"bad batch address");
     issued_in_batch++;
   end
 end
 always @(posedge clk) if(row_accept && end_of_row) ends_in_batch++;
 int row_requests=0, peak_refill, fill_start;
 // Simulation row scheduler: retain three rows across x, replay per filter group.
 initial forever begin
   wait(load_input===1);
   if(x==0) begin
     for(int r=(y==0?0:y+kernel/2); r<=y+kernel/2 && r<w;r++) begin
       @(negedge clk); input_row=r;input_channel=0;fill_start=tick;ends_in_batch=0;subreq=1;
       wait(done_engine);if(ends_in_batch!=d || issued_in_batch!=d*input_row_bytes/16) $fatal(1,"batch length");@(negedge clk);subreq=0;wait(!done_engine);
       if(tick-fill_start>peak_refill) peak_refill=tick-fill_start;
       row_requests+=d;
     end
   end
   @(negedge clk);input_load_done=1;wait(!load_input);@(negedge clk);input_load_done=0;
 end

 bit go;wire sent,wen,wdf;wire [26:0] waddr;wire [2:0] wcmd;wire [15:0] mask;
 logic [26:0] dst,plane_bytes;logic [3:0] npos,nfilters;
 wire signed [7:0] results[0:7][0:7];
 for(genvar i=0;i<8;i++) for(genvar j=0;j<8;j++) assign results[i][j]=0;
 MIG_write writer(.ui_clk(ui),.rst,.writing_tile(go),.overwrite_safe(1'b1),.transfer_complete(sent),
   .first_byte(dst),.channel_stride(plane_bytes),.positions(npos),.filters(nfilters),.results,
   .init_calib_complete,.app_wdf_rdy(1'b1),.app_wdf_wren(wdf),.app_wdf_mask(mask),
   .app_rdy,.app_en(wen),.app_cmd(wcmd),.app_addr(waddr));
 ddr_timing mem(.ui,.rst,.en(wen|ren),.write_data(wdf),.cmd(wen?wcmd:rcmd),
   .addr(wen?waddr:raddr),.mask,.ready(app_rdy),.valid(app_rd_data_valid),.data(app_rd_data));
 int output_samples=0;
 task automatic write_slice(int ox,oy,len);
   int stride;
   stride=16*((ow+15)/16);
   dst=om+(filter0*ow+oy)*stride+ox;plane_bytes=ow*stride;
   npos=len;nfilters=filters;
   if(mode==0 && (dst!=first_byte || plane_bytes!=channel_stride)) $fatal(1,"B descriptor");
   @(negedge ui);go=1;wait(sent);@(negedge ui);go=0;wait(!sent);
   output_samples+=len*nfilters;
 endtask
 initial forever begin
   wait(writing_tile===1);
   if(mode!=0) repeat(positions+2) @(posedge clk);
   if(mode==0) write_slice(x,y,positions);
   else if(mode==2 && y%2) write_slice(x/2,y/2,positions/2);
   else if(mode==1 && x+positions==w) begin
     // A row staging buffer drains completed stride-1 results in 8-byte slices.
     repeat(1+(y+1==w ? w+1:0)) @(posedge clk);
     for(int oy=(y==0?0:y-1);oy<=(y+1==w?y:y-1);oy++)
       for(int ox=0;ox<ow;ox+=8) write_slice(ox,oy,ow-ox<8?ow-ox:8);
   end
   @(negedge ui);write_complete=1;wait(!writing_tile);@(negedge ui);write_complete=0;
 end
 always @(posedge clk) begin
   tick++;
   if(load_weight) wwait++;
   if(load_input) iwait++;
   if(write_tile) owait++;
   if(tile_out_ack) tiles++;
 end
 task automatic run_layer(int id,width,depth,filters_n,ks,pooling);
   int t0,expected_rows;
   @(negedge clk);w=width;d=depth;f=filters_n;kernel=ks;mode=pooling;layer_number=id;
   im=(id%2)?'h1000000:'h1400000;om=(id%2)?'h1400000:'h1000000;
   ow=(mode==2)?width/2:width;
   mem.verify_input=(id>1);mem.expected_width=w;mem.expected_stride=16*((width+15)/16);mem.read_base=im;
   // Invalidate output bytes so later reads cannot pass on stale activations.
   for(int i=0;i<filters_n*ow*((ow+15)/16);i++) mem.initialized[(om-'h1000000)/16+i]=0;
   tiles=0;row_requests=0;peak_refill=0;output_samples=0;wwords=0;rbytes=0;
   iwait=0;wwait=0;owait=0;t0=tick;
   layer_start=1;@(negedge clk);layer_start=0;
   wait(layer_done);@(negedge clk);
   expected_rows=width*depth*((filters_n+7)/8);
   if(tiles!=width*((width+7)/8)*((filters_n+7)/8) || row_requests!=expected_rows ||
      rbytes!=expected_rows*mem.expected_stride || wwords!=((filters_n+7)/8)*ks*ks*depth ||
      output_samples!=ow*ow*filters_n) $fatal(1,"layer coverage %0d",id);
   $display("NET layer=%0d clocks=%0d weight=%0d input=%0d output=%0d rows=%0d tiles=%0d",id,
       tick-t0,wwait,iwait,owait,row_requests,tiles);
   $display("DEADLINE layer=%0d max_refill=%0d single_tile_feed=%0d row_feed=%0d",id,peak_refill,k,((width+7)/8)*k);
   layer_ack=1;@(negedge clk);layer_ack=0;
   base_weights+=((filters_n+7)/8)*((8*ks*ks*depth+15)/16)*16;
 endtask
 initial begin
   tick=0;base_weights='h3000000;repeat(40) @(negedge ui);rst=0;repeat(20) @(negedge clk);
   run_layer(1,416,3,16,3,2);run_layer(2,208,16,32,3,2);run_layer(3,104,32,64,3,2);
   run_layer(4,52,64,128,3,2);run_layer(5,26,128,256,3,2);run_layer(6,13,256,512,3,1);
   run_layer(7,13,512,1024,3,0);run_layer(8,13,1024,512,3,0);run_layer(9,13,512,425,1,0);
   $display("PASS whole network reads=%0d writes=%0d refreshes=%0d",mem.reads,mem.writes,mem.refreshes);
   $finish;
 end
 initial #8s $fatal(1,"network timeout layer=%0d tiles=%0d",layer_number,tiles);
endmodule





