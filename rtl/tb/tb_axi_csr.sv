`timescale 1ns/1ps
module tb_axi_csr;
  logic clk=0, resetn;
  always #5 clk=~clk;
  logic [31:0] awaddr, wdata, araddr, rdata;
  logic awvalid, awready, wvalid, wready, bvalid, bready, arvalid, arready, rvalid, rready;
  logic [3:0] wstrb;
  logic [1:0] bresp, rresp;
  logic bert_en, cnt_rst, loopback_en, hold_lock, meas_start, err_inject, snap_trig, xcvr_wr, xcvr_rd;
  logic [1:0] prbs_mode;
  logic [31:0] dwell_words, xcvr_wdata;
  logic [23:0] xcvr_addr;

  axi_csr dut (
    .clk(clk), .resetn(resetn),
    .s_axi_awaddr(awaddr), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
    .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
    .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
    .s_axi_araddr(araddr), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
    .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
    .bert_en(bert_en), .cnt_rst(cnt_rst), .loopback_en(loopback_en), .hold_lock(hold_lock),
    .prbs_mode(prbs_mode), .meas_start(meas_start), .err_inject(err_inject), .dwell_words(dwell_words), .snap_trig(snap_trig),
    .xcvr_addr(xcvr_addr), .xcvr_wdata(xcvr_wdata), .xcvr_wr(xcvr_wr), .xcvr_rd(xcvr_rd),
    .pll_lock(1'b1), .rx_aligned(1'b1), .meas_busy(1'b0), .snap_busy(1'b1), .xcvr_busy(1'b0), .meas_invalid(1'b1),
    .bit_cnt(64'h1122334455667788), .err_cnt(64'h00000000000000AA), .max_burst(32'd7),
    .meas_err(64'h0000_0001_0000_0042), .xcvr_rdata(32'hCAFE0001), .dp_width(8'd32));

  task automatic wr(input [31:0] a, input [31:0] d, input [3:0] strb = 4'hF);
    @(negedge clk); awaddr=a; awvalid=1; wdata=d; wstrb=strb; wvalid=1;
    wait(bvalid); @(negedge clk); awvalid=0; wvalid=0; bready=1;
    @(negedge clk); bready=0;
  endtask
  task automatic rd(input [31:0] a, output [31:0] d);
    @(negedge clk); araddr=a; arvalid=1;
    wait(rvalid); d=rdata; @(negedge clk); arvalid=0; rready=1;
    @(negedge clk); rready=0;
  endtask
  task automatic chk(input [31:0] a, input [31:0] e, input string what);
    logic [31:0] v; rd(a, v);
    if (v !== e) begin $error("%s: read %h expected %h", what, v, e); $fatal(1); end
  endtask

  int n_inj=0, n_cnt=0, n_meas=0, n_snap=0, n_wr=0, n_rd=0, wide=0;
  logic inj_q=0, cnt_q=0, meas_q=0, snap_q=0, wr_q=0, rd_q=0;
  always @(posedge clk) begin
    n_inj += err_inject; n_cnt += cnt_rst; n_meas += meas_start; n_snap += snap_trig; n_wr += xcvr_wr; n_rd += xcvr_rd;
    if ((err_inject & inj_q) | (cnt_rst & cnt_q) | (meas_start & meas_q) | (snap_trig & snap_q) | (xcvr_wr & wr_q) | (xcvr_rd & rd_q)) wide++;
    inj_q <= err_inject; cnt_q <= cnt_rst; meas_q <= meas_start; snap_q <= snap_trig; wr_q <= xcvr_wr; rd_q <= xcvr_rd;
  end

  initial begin
    resetn=0; awvalid=0; wvalid=0; bready=0; arvalid=0; rready=0;
    repeat(4) @(negedge clk); resetn=1;

    chk(32'h00, 32'h0, "CTRL reset");
    chk(32'h10, 32'd31250, "DWELL reset");
    chk(32'h64, 32'h0000_0220, "INFO width/version");
    $display("reset values and INFO verified");

    wr(32'h00, 32'h0000_001D);
    if (!bert_en || !loopback_en || !hold_lock || prbs_mode !== 2'b01) begin $error("CTRL fields"); $fatal(1); end
    chk(32'h00, 32'h0000_001D, "CTRL readback");

    wr(32'h00, 32'h0000_00E3);   // cnt_rst + meas_start + err_inject pulses, PRBS31, bert_en
    wr(32'h14, 32'h1);
    wr(32'h28, 32'h1);
    wr(32'h28, 32'h2);
    repeat(3) @(posedge clk); #1;
    if (n_inj!==1 || n_cnt!==1 || n_meas!==1 || n_snap!==1 || n_wr!==1 || n_rd!==1 || wide!==0) begin
      $error("W1P pulses inj=%0d cnt=%0d meas=%0d snap=%0d wr=%0d rd=%0d wide=%0d", n_inj, n_cnt, n_meas, n_snap, n_wr, n_rd, wide); $fatal(1);
    end
    chk(32'h00, 32'h0000_0021, "W1P bits read back 0");
    chk(32'h28, 32'h0, "XCVR_CMD reads 0");
    $display("six W1P fields: exactly one single-cycle pulse each, read back 0");

    wr(32'h10, 32'hFFFF_FF42, 4'b0001);
    chk(32'h10, (32'd31250 & 32'hFFFFFF00) | 32'h42, "byte-strobe DWELL");
    wr(32'h20, 32'hFFAB_CDEF);
    chk(32'h20, 32'h00AB_CDEF, "XCVR_ADDR 24-bit");
    wr(32'h24, 32'h1234_5678);
    if (xcvr_addr !== 24'hABCDEF || xcvr_wdata !== 32'h12345678) begin $error("xcvr outputs"); $fatal(1); end
    $display("byte strobes and reconfig address/data verified");

    chk(32'h40, 32'h0000_0057, "STATUS packing");
    chk(32'h44, 32'h55667788, "BIT_LO");
    chk(32'h48, 32'h11223344, "BIT_HI");
    chk(32'h4C, 32'h000000AA, "ERR_LO");
    chk(32'h54, 32'd7, "BURST");
    chk(32'h58, 32'h42, "MEAS_ERR_LO");
    chk(32'h5C, 32'h1, "MEAS_ERR_HI");
    chk(32'h60, 32'hCAFE0001, "XCVR_RDATA");

    for (int i = 0; i < 8; i++) begin
      wr(32'h10, i * 32'h01010101);
      chk(32'h10, i * 32'h01010101, "back-to-back");
    end
    $display("8 back-to-back write/read pairs verified");

    chk(32'h08, 32'hDEAD_BEEF, "removed TX/RX_CFG offset");
    chk(32'hF0, 32'hDEAD_BEEF, "unmapped");
    $display("unmapped addresses return sentinel");

    $display("tb_axi_csr PASS");
    $finish;
  end
endmodule
