  // Drive the native interface of the vendor MIG and time completed transfers.
  reg [26:0] a_byte;
  reg [2:0] cmd;
  reg en, wen;
  reg [127:0] data;
  reg [15:0] mask;
  assign app_addr=a_byte>>1;
  assign app_cmd=cmd;
  assign app_en=en;
  assign app_wdf_wren=wen;
  assign app_wdf_end=wen;
  assign app_wdf_data=data;
  assign app_wdf_mask=mask;
  assign tg_compare_error=0;
  integer cycle=0,received=0;
  reg checking;
  always @(posedge clk) begin
    cycle=cycle+1;
    if(app_rd_data_valid) begin
       received=received+1;
       if(checking && app_rd_data !== {8{16'h1357}}) $fatal(1,"DDR data mismatch");
    end
  end
  task writebeat(input integer addr);
    begin
      @(negedge clk); a_byte=addr;cmd=0;wen=1;
      @(posedge clk);while(!app_wdf_rdy) @(posedge clk);
      @(negedge clk);wen=0;en=1;
      @(posedge clk);while(!app_rdy) @(posedge clk);
      @(negedge clk);en=0;
    end
  endtask
  task readrun(input integer addr,beats,weight);
    integer startcycle,issued,base,ret;
    begin
      @(negedge clk);startcycle=cycle;base=received;issued=0;
      while(received-base<beats) begin
        ret=received-base;
        // Max seven pending reads. Weight BRAM accepts eight bytes per engine clock.
        en=issued<beats && issued-ret<7 && (!weight || issued*2*81 < (cycle-startcycle+12)*100);
        cmd=1;a_byte=addr+16*issued;
        @(posedge clk);if(en && app_rdy) issued=issued+1;
        @(negedge clk);
      end
      en=0;
      $display("DDR_READ beats=%0d weight=%0d clocks=%0d",beats,weight,cycle-startcycle);
    end
  endtask
  integer i,j,t,n;
  initial begin
    en=0;wen=0;mask=0;data={8{16'h1357}};checking=0;
    wait(init_calib_complete); repeat(20) @(posedge clk);
    writebeat('h1000000); checking=1;readrun('h1000000,1,0);checking=0;
    for(j=0;j<2;j=j+1) begin
      for(i=0;i<6;i=i+1) begin
        case(i) 0:n=1;1:n=2;2:n=4;3:n=7;4:n=13;5:n=26;endcase
        readrun('h1000000+j*32768+i*4096,n,0);
      end
      for(i=0;i<3;i=i+1) begin
        case(i) 0:n=14;1:n=72;2:n=144;3:n=288;4:n=576;5:n=1152;6:n=2304;7:n=4608;8:n=256;endcase
        readrun('h3000000+j*131072,n,1);
      end
      t=cycle;
      for(i=0;i<128;i=i+1) writebeat('h1800000+(i%8)*173056+(i/8)*16);
      $display("DDR_WRITE beats=128 clocks=%0d",cycle-t);
    end
    $display("PASS DDR device probe");$finish;
  end

