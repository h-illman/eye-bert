module prbs_gen #(
  parameter int W = 32
) (
  input  logic         clk,
  input  logic         rst_n,
  input  logic [1:0]   mode,
  input  logic         en,
  output logic [W-1:0] data
);

  localparam logic [6:0]  POLY7  = 7'h41;
  localparam logic [14:0] POLY15 = 15'h4001;
  localparam logic [30:0] POLY31 = 31'h10000001;

  logic [6:0]   r7,  n7;
  logic [14:0]  r15, n15;
  logic [30:0]  r31, n31;
  logic [W-1:0] d7, d15, d31;

  // W serial steps per clock, data[0] first in time; synthesis flattens this to the matrix-power XOR network
  always_comb begin
    n7 = r7; n15 = r15; n31 = r31;
    for (int i = 0; i < W; i++) begin
      d7[i]  = n7[6];   n7  = {n7[5:0],   1'b0} ^ (n7[6]   ? POLY7  : '0);
      d15[i] = n15[14]; n15 = {n15[13:0], 1'b0} ^ (n15[14] ? POLY15 : '0);
      d31[i] = n31[30]; n31 = {n31[29:0], 1'b0} ^ (n31[30] ? POLY31 : '0);
    end
    unique case (mode)
      2'b00:   data = d7;
      2'b01:   data = d15;
      default: data = d31;
    endcase
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      r7  <= 7'b1;
      r15 <= 15'b1;
      r31 <= 31'b1;
    end else if (en) begin
      r7  <= n7;
      r15 <= n15;
      r31 <= n31;
    end
  end

endmodule
