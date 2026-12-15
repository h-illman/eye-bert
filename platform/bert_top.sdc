# Eyebert timing constraints
#
# Three clock domains, all mutually asynchronous:
#   hps_clk      CSR block, reconfiguration window (reconfig_clk), result capture
#   xcvr_tx_clk  PRBS generator (PHY tx_clkout)
#   xcvr_rx_clk  checker and gated window (PHY rx_clkout, recovered from the line)
# Every crossing between them is a 2FF level sync, a toggle event or a req/ack
# handshake (docs/architecture.md, CDC), so the groups are cut here.
# The 6.4 ns refclk period assumes a 156.25 MHz reference; update it if the
# GTS PHY IP is generated with another reference clock.

create_clock -name xcvr_refclk -period 6.400 [get_ports xcvr_refclk_p]
create_clock -name hps_clk     -period 10.000 [get_ports hps_clk]

# The GTS PHY IP writes its own constraints for tx_clkout and rx_clkout. These two
# lines only name them for the groups below; delete them if Quartus reports the
# clocks as already defined by the IP.
create_generated_clock -name xcvr_tx_clk -source [get_ports xcvr_refclk_p] [get_pins u_native_phy|tx_clkout]
create_generated_clock -name xcvr_rx_clk -source [get_ports xcvr_refclk_p] [get_pins u_native_phy|rx_clkout]

set_clock_groups -asynchronous \
    -group [get_clocks hps_clk] \
    -group [get_clocks {xcvr_tx_clk xcvr_refclk}] \
    -group [get_clocks xcvr_rx_clk]

# Reset synchronizers: async assert from hps_resetn, sync deassert per domain.
set_false_path -from [get_ports hps_resetn]
set_false_path -to [get_registers {*rstn_t_s* *rstn_x_s*}]

# Serial pins are hard transceiver pins; no I/O delay constraints apply.
