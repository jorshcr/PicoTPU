`timescale 1ns/1ps
// Strict-order, transaction-level MIG application port. Times in 81 MHz UI clocks.
// x16 BL8, 2 KiB DRAM rows, BANK_ROW_COLUMN, four memory clocks per UI clock.
// Completed writes retain byte masks. Network benchmark uses zero synthetic values.
module ddr_timing #(parameter CHECK_MAP_RANGE=1)(input bit ui, rst, en, write_data,
 input logic [2:0] cmd, input logic [26:0] addr, input logic [15:0] mask,
 output wire ready, output logic valid, output logic [127:0] data);
 integer tick=0, next_cmd=0, next_data=0, head=0,tail=0;
 integer due[0:31], open_row[0:7], fresh=0;
 integer hits=0,misses=0,refreshes=0,reads=0,writes=0;
 bit prev_write, pending_write, write_train;
 logic [15:0] saved_mask;
 // Generated MIG probe: 23-24 UI clocks for a cold single-beat read. 
 integer latency=20, last_write_tick=-100;
 bit rough;
 initial begin
   rough=$test$plusargs("ROUGH");
   if(rough) latency=12;
 end
 // Check all *logical* intermediate feature bytes have been written before use.
 bit [15:0] initialized[0:524287]; // two 4 MiB feature subranges at 16 MiB
 bit verify_input; int expected_width, expected_stride, read_base;
 int bank,row,byte_addr,slot,col_offset;
 assign ready = !rst && tick>=next_cmd && tick>=fresh && tail-head<24;
 always @(posedge ui) begin
   tick<=tick+1;valid<=0;
   if(rst) begin
     head<=0;tail<=0;next_cmd<=0;next_data<=0;fresh<=0;pending_write<=0;
     for(int b=0;b<8;b++) open_row[b]<=-1;
   end else begin
     if(write_data) begin saved_mask<=mask;pending_write<=1;end
     if(head!=tail && due[head%32]<=tick) begin
       head<=head+1;valid<=1;data<=0;
     end
     if(en && ready) begin
       byte_addr=addr*2;bank=(byte_addr>>24)&7;row=(byte_addr>>11)&8191;
       if(open_row[bank]==row) hits++;else misses++;
       // Decode + precharge/activate + column latency. Serialize direction changes.
       next_cmd<=tick+1+(open_row[bank]==row ? 0:(cmd==0 && !rough ? 8:3))+(prev_write!=(cmd==0)?1:0);
       open_row[bank]<=row;
       prev_write<=cmd==0;
       slot=(byte_addr-'h1000000)/16;
       if(cmd==1) begin
         int arrival;
         arrival=tick+latency+(open_row[bank]==row?0:3)+(rough ? (prev_write?1:0) : (prev_write && write_train && tick-last_write_tick<16 ? 20:0));
         if(arrival<=next_data) arrival=next_data+1;
         next_data<=arrival;due[tail%32]<=arrival;tail<=tail+1;reads++;
         if(verify_input && byte_addr>=read_base && byte_addr<read_base+'h400000) begin
           col_offset=(byte_addr-read_base)%expected_stride;
           for(int j=0;j<16;j++) if(col_offset+j<expected_width && !initialized[slot][j])
             $fatal(1,"DDR read before output write at %h",byte_addr+j);
         end
       end else begin
         if(!pending_write || (CHECK_MAP_RANGE && (slot<0 || slot>=524288))) $fatal(1,"invalid write");
         if(slot>=0 && slot<524288) initialized[slot]<=initialized[slot] | ~saved_mask;
         pending_write<=0;write_train<=(tick-last_write_tick<16);last_write_tick<=tick;writes++;
       end
     end
     // 7.8 us refresh interval, ~128 ns tRFC for the 1 Gb part.
     if(tick%633==632) begin
       fresh<=tick+12;refreshes++;
       for(int b=0;b<8;b++) open_row[b]<=-1;
     end
   end
 end
endmodule






