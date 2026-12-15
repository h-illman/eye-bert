`timescale 1ns/1ps

module tb_prbs_gen;

  parameter int W = 32;

  logic         clk = 0;
  logic         rst_n;
  logic [1:0]   mode;
  logic         en;
  logic [W-1:0] data;

  prbs_gen #(.W(W)) dut (.*);

  always #5 clk = ~clk;

  localparam int NBITS = 1 << 15;

  // golden: the bit-serial Galois LFSRs, one step per bit
  logic [6:0]  g7;
  logic [14:0] g15;
  logic [30:0] g31;
  longint      pass_cnt;

  function automatic logic [6:0] step7(logic [6:0] s);
    step7 = {s[5:0], 1'b0} ^ (s[6] ? 7'h41 : 7'h0);
  endfunction
  function automatic logic [14:0] step15(logic [14:0] s);
    step15 = {s[13:0], 1'b0} ^ (s[14] ? 15'h4001 : 15'h0);
  endfunction
  function automatic logic [30:0] step31(logic [30:0] s);
    step31 = {s[29:0], 1'b0} ^ (s[30] ? 31'h10000001 : 31'h0);
  endfunction

  // random stalls (en=0) must freeze the stream, not skip or repeat bits
  task automatic run_mode(input logic [1:0] m);
    logic [6:0]   t7;
    logic [14:0]  t15;
    logic [30:0]  t31;
    logic [W-1:0] golden;
    int           nbits = 0;
    mode = m; en = 0; rst_n = 0;
    g7 = 7'b1; g15 = 15'b1; g31 = 31'b1;
    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1;
    while (nbits < NBITS) begin
      @(negedge clk);
      t7 = g7; t15 = g15; t31 = g31;
      for (int i = 0; i < W; i++) begin
        golden[i] = (m == 2'b00) ? t7[6] : (m == 2'b01) ? t15[14] : t31[30];
        t7 = step7(t7); t15 = step15(t15); t31 = step31(t31);
      end
      if (data !== golden) begin
        $error("W=%0d mode %0d bit %0d: dut=%h golden=%h", W, m, nbits, data, golden);
        $fatal(1);
      end
      en = ($urandom % 4) != 0;
      if (en) begin
        g7 = t7; g15 = t15; g31 = t31;
        nbits += W;
      end
    end
    pass_cnt += nbits;
    @(negedge clk);
    en = 0;
  endtask

  initial begin
    pass_cnt = 0;
    run_mode(2'b00);
    run_mode(2'b01);
    run_mode(2'b10);
    $display("tb_prbs_gen PASS (W=%0d): %0d bits verified across PRBS7/15/31 with random stalls", W, pass_cnt);
    $finish;
  end

endmodule
