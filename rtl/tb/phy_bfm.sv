`timescale 1ns/1ps

// behavioral Native PHY: W-bit parallel words, LSB first, bit-level loopback delay that need not be a
// multiple of W, tx and rx clocks at the same rate but different phase (as a CDR-recovered clock is)
module native_phy_xcvr #(
  parameter int    W          = 32,
  parameter int    RCFG_AW    = 18,
  parameter int    LOOP_DELAY = 45,
  parameter real   HALF_UI_NS = 5.12,
  parameter real   RX_SKEW_NS = 3.3
) (
  input  logic               tx_pll_refclk,
  input  logic               rx_cdr_refclk,
  input  logic               reset,
  input  logic               tx_coreclkin,
  input  logic               rx_coreclkin,
  output logic               tx_clkout,
  output logic               rx_clkout,
  input  logic [W-1:0]       tx_parallel_data,
  output logic [W-1:0]       rx_parallel_data,
  output logic               tx_serial_data,
  output logic               tx_serial_data_n,
  input  logic               rx_serial_data,
  input  logic               rx_serial_data_n,
  input  logic               rx_seriallpbken,
  output logic               pll_locked,
  output logic               tx_ready,
  output logic               rx_ready,
  output logic               rx_is_lockedtodata,
  input  logic               reconfig_clk,
  input  logic               reconfig_reset,
  input  logic [RCFG_AW-1:0] reconfig_address,
  input  logic               reconfig_read,
  input  logic               reconfig_write,
  input  logic [31:0]        reconfig_writedata,
  output logic [31:0]        reconfig_readdata,
  output logic               reconfig_readdatavalid,
  output logic               reconfig_waitrequest
);

  logic tclk = 0, rclk = 0;
  initial begin
    fork
      forever #(HALF_UI_NS) tclk = ~tclk;
      begin #(RX_SKEW_NS); forever #(HALF_UI_NS) rclk = ~rclk; end
    join
  end
  assign tx_clkout = tclk;
  assign rx_clkout = rclk;

  logic [W-1:0] inject = '0;     // XOR mask applied to the next rx word (TB-driven)
  int           corrupt_pct = 0; // random per-bit flip probability in percent (TB-driven)

  bit line [$];
  initial repeat (LOOP_DELAY) line.push_back(1'b0);

  always @(posedge tclk) if (!reset) for (int i = 0; i < W; i++) line.push_back(tx_parallel_data[i]);

  always @(posedge rclk) begin
    logic [W-1:0] w;
    for (int i = 0; i < W; i++) w[i] = (line.size() > 0) ? line.pop_front() : 1'b0;
    for (int i = 0; i < W; i++) if (corrupt_pct > 0 && ($urandom % 100) < corrupt_pct) w[i] = ~w[i];
    rx_parallel_data <= w ^ inject;
  end

  assign tx_serial_data   = tx_parallel_data[0];
  assign tx_serial_data_n = ~tx_parallel_data[0];

  int lock_ctr = 0;
  always_ff @(posedge tclk) if (reset) lock_ctr <= 0; else if (lock_ctr < 50) lock_ctr <= lock_ctr + 1;
  assign pll_locked         = lock_ctr >= 20;
  assign rx_is_lockedtodata = lock_ctr >= 40;
  assign tx_ready           = pll_locked;
  assign rx_ready           = rx_is_lockedtodata;

  // reconfig: 256-word register file, 3 waitstates per access; read data returns with
  // readdatavalid 2 cycles after the read is accepted (pipelined, as on the GTS PHY)
  logic [31:0] rmem [0:255];
  int          rwait = 0;
  logic [31:0] rd_q [0:1];
  logic [1:0]  rv_q = '0;
  initial for (int i = 0; i < 256; i++) rmem[i] = 32'hA5000000 | i;
  assign reconfig_waitrequest   = (reconfig_read | reconfig_write) && rwait != 3;
  assign reconfig_readdata      = rv_q[1] ? rd_q[1] : 32'hXXXXXXXX;
  assign reconfig_readdatavalid = rv_q[1];
  always_ff @(posedge reconfig_clk) begin
    rv_q    <= {rv_q[0], 1'b0};
    rd_q[1] <= rd_q[0];
    if (reconfig_read | reconfig_write) begin
      if (rwait != 3) rwait <= rwait + 1;
      else begin
        if (reconfig_write) rmem[reconfig_address[7:0]] <= reconfig_writedata;
        if (reconfig_read) begin
          rd_q[0] <= rmem[reconfig_address[7:0]];
          rv_q[0] <= 1'b1;
        end
        rwait <= 0;
      end
    end
  end

endmodule
