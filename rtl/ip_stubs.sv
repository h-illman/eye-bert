// elaboration-only stand-in for the generated Agilex 5 transceiver PHY IP; simulation uses rtl/tb/phy_bfm.sv
(* black_box *)
module native_phy_xcvr #(
  parameter int W       = 32,
  parameter int RCFG_AW = 18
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
endmodule
