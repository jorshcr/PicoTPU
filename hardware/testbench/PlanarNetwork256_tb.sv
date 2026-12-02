`timescale 1ns/1ps
// PlanarNetwork256_tb: real network at 256 on the board's planar_network_256.mem (PlanarNetworkCheck).
module PlanarNetwork256_tb;
    PlanarNetworkCheck #(.SIZE(256)) check ();
endmodule
