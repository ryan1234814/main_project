`timescale 1ns/1ps

// XSim driver for the Bluespec-generated Shakti-C simulation top.
module tb_mkTbSoc;
  reg CLK = 1'b0;
  reg RST_N = 1'b0;
  integer max_cycles;
  integer cycles = 0;

  mkTbSoc dut (.CLK(CLK), .RST_N(RST_N));

  always #5 CLK = ~CLK;

  initial begin
    if (!$value$plusargs("MAX_CYCLES=%d", max_cycles))
      max_cycles = 10000000;
    #107 RST_N = 1'b1;
  end

  always @(posedge CLK) begin
    if (RST_N) begin
      cycles = cycles + 1;
      if (cycles >= max_cycles) begin
        $display("AISS XSim timeout after %0d cycles", max_cycles);
        $finish(1);
      end
    end
  end

  initial begin
    $dumpfile("aiss_xsim.vcd");
    $dumpvars(0, tb_mkTbSoc);
  end
endmodule
