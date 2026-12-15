`timescale 1ns/1ps

module tb_bert_top;

  localparam int W = 32;

  logic clk = 0, resetn;
  always #5 clk = ~clk;

  logic [31:0] awaddr, wdata, araddr, rdata;
  logic awvalid, awready, wvalid, wready, bvalid, bready, arvalid, arready, rvalid, rready;
  logic [3:0]  wstrb;
  logic [1:0]  bresp, rresp;
  logic tx_p, tx_n;

  bert_top #(.W(W)) dut (
    .hps_clk(clk), .hps_resetn(resetn),
    .xcvr_refclk_p(1'b0), .xcvr_refclk_n(1'b1),
    .tx_serial_p(tx_p), .tx_serial_n(tx_n), .rx_serial_p(tx_p), .rx_serial_n(tx_n),
    .s_axi_awaddr(awaddr), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
    .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
    .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
    .s_axi_araddr(araddr), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
    .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready)
  );

  task automatic wr(input [31:0] a, input [31:0] d);
    @(negedge clk); awaddr=a; awvalid=1; wdata=d; wstrb=4'hF; wvalid=1;
    wait(bvalid); @(negedge clk); awvalid=0; wvalid=0; bready=1;
    @(negedge clk); bready=0;
  endtask

  task automatic rd(input [31:0] a, output [31:0] d);
    @(negedge clk); araddr=a; arvalid=1;
    wait(rvalid); d=rdata; @(negedge clk); arvalid=0; rready=1;
    @(negedge clk); rready=0;
  endtask

  task automatic fail(input string m); $error("%s", m); $fatal(1); endtask

  task automatic wait_status(input int bit_i, input logic val, input string what);
    logic [31:0] s; int t = 0;
    do begin rd(32'h40, s); if (++t > 20000) fail({"timeout waiting for ", what}); end while (s[bit_i] !== val);
  endtask

  task automatic snapshot(output [63:0] bits, output [63:0] errs, output [31:0] burst);
    logic [31:0] lo, hi;
    wr(32'h14, 32'h1);
    wait_status(4, 0, "snap_busy");
    rd(32'h44, lo); rd(32'h48, hi); bits = {hi, lo};
    rd(32'h4C, lo); rd(32'h50, hi); errs = {hi, lo};
    rd(32'h54, burst);
  endtask

  // start a window; returns once the CSR has accepted it, checking busy is visible immediately
  task automatic meas_start(input [31:0] dwell, input [31:0] ctrl);
    logic [31:0] s;
    wr(32'h10, dwell);
    wr(32'h00, ctrl | 32'h40);
    rd(32'h40, s);
    if (!s[3]) fail("meas_busy not visible on the read right after meas_start");
  endtask

  task automatic meas_result(output [63:0] errs, output logic invalid);
    logic [31:0] s, lo, hi;
    wait_status(3, 0, "meas_busy");
    rd(32'h40, s); invalid = s[6];
    rd(32'h58, lo); rd(32'h5C, hi); errs = {hi, lo};
  endtask

  task automatic inject(input logic [W-1:0] mask);
    @(negedge dut.u_native_phy.rclk); dut.u_native_phy.inject = mask;
    @(negedge dut.u_native_phy.rclk); dut.u_native_phy.inject = '0;
  endtask

  logic [31:0] v, mb;
  logic [63:0] b0, e0, b1, e1, me;
  logic        inv;
  localparam logic [31:0] RUN31 = 32'h21, RUN7 = 32'h01;

  initial begin
    resetn=0; awvalid=0; wvalid=0; bready=0; arvalid=0; rready=0;
    repeat(10) @(negedge clk); resetn=1;
    repeat(10) @(negedge clk);

    rd(32'h64, v);
    if (v[7:0] != W || v[15:8] != 2) fail("INFO");
    $display("INFO: W=%0d, register map v%0d", v[7:0], v[15:8]);

    wr(32'h00, RUN31);
    wait_status(0, 1, "pll_lock");
    wait_status(1, 1, "rx_aligned");
    $display("pll_lock, then rx_aligned through a 45-bit loopback (not a multiple of W) across 3 clock domains");

    meas_start(1000, RUN31);
    meas_result(me, inv);
    if (inv || me != 0) fail("clean window");
    $display("clean window: %0d bits, 0 errors, busy visible immediately after the write", 1000*W);

    wr(32'h00, RUN31 | 32'h2);
    repeat(200) @(negedge clk);
    snapshot(b0, e0, mb);
    if (b0 == 0 || b0 % W != 0 || e0 != 0) fail("snapshot after cnt_rst");
    $display("cnt_rst crosses as a toggle; snapshot bits=%0d errs=0", b0);

    // exact errors through the full stack, counted identically by the window and the running counters
    meas_start(4000, RUN31);
    repeat(20) @(negedge dut.u_native_phy.rclk);
    inject(32'h0000_0001); repeat(7) @(negedge dut.u_native_phy.rclk);
    inject(32'h8000_0000); repeat(7) @(negedge dut.u_native_phy.rclk);
    inject(32'h0001_0000); repeat(7) @(negedge dut.u_native_phy.rclk);
    @(negedge dut.u_native_phy.rclk); dut.u_native_phy.inject = 32'hC000_0000;
    @(negedge dut.u_native_phy.rclk); dut.u_native_phy.inject = 32'h0000_0001;
    @(negedge dut.u_native_phy.rclk); dut.u_native_phy.inject = '0;
    meas_result(me, inv);
    snapshot(b1, e1, mb);
    if (inv || me != 6) fail($sformatf("window errs=%0d expected 6", me));
    if (e1 - e0 != 6 || mb != 3) fail($sformatf("running errs=%0d burst=%0d expected 6/3", e1 - e0, mb));
    $display("6 injected errors: window=6, running=6, burst across a word boundary=3");

    // CTRL.err_inject: one error per write, inserted on the TX side, counted exactly
    meas_start(4000, RUN31);
    repeat(3) begin wr(32'h00, RUN31 | 32'h80); repeat(40) @(negedge clk); end
    meas_result(me, inv);
    if (inv || me != 3) fail($sformatf("err_inject window errs=%0d expected 3", me));
    $display("CTRL.err_inject: 3 writes -> exactly 3 errors through TX, loop and checker");

    // eye-edge point: 50%% bit errors inside a window, lock held by the window itself
    meas_start(2000, RUN31);
    dut.u_native_phy.corrupt_pct = 50;
    meas_result(me, inv);
    if (inv || me < 2000*W*4/10 || me > 2000*W*6/10) fail($sformatf("eye-edge window errs=%0d", me));
    $display("50%% corruption inside a window: valid, %0d/%0d errors (BER %0.3f)", me, 2000*W, real'(me)/(2000*W));
    wait_status(1, 0, "loss of lock after the window under continued corruption");
    dut.u_native_phy.corrupt_pct = 0;
    wait_status(1, 1, "relock");
    $display("loss of lock once the window closed, relock once corruption stopped");

    // CTRL.hold_lock keeps the checker locked while software moves the sampler between windows
    wr(32'h00, RUN31 | 32'h8);
    dut.u_native_phy.corrupt_pct = 50;
    repeat(400) @(negedge clk);
    rd(32'h40, v); if (!v[1]) fail("hold_lock did not hold");
    meas_start(500, RUN31 | 32'h8);
    meas_result(me, inv);
    if (inv) fail("window under hold_lock invalid");
    dut.u_native_phy.corrupt_pct = 0;
    wr(32'h00, RUN31);
    $display("hold_lock: locked through 4 us of 50%% errors, window valid (%0d errors)", me);

    wr(32'h00, 32'h20);
    meas_start(100, 32'h20);
    meas_result(me, inv);
    if (!inv) fail("window with bert_en off not flagged");
    $display("window with the checker disabled is flagged invalid");

    wr(32'h00, RUN7);
    wait_status(1, 1, "PRBS7 lock");
    meas_start(1000, RUN7);
    meas_result(me, inv);
    if (inv || me != 0) fail("PRBS7 window");
    $display("PRBS7: lock and clean window");

    rd(32'h40, v); if (v[5]) fail("xcvr_busy at idle");
    wr(32'h20, 32'h12); wr(32'h24, 32'hDEAD_BEEF); wr(32'h28, 32'h1);
    wait_status(5, 0, "xcvr write");
    wr(32'h20, 32'h07); wr(32'h28, 32'h2); wait_status(5, 0, "xcvr read");
    rd(32'h60, v); if (v != 32'hA500_0007) fail($sformatf("xcvr read 0x07 = %h", v));
    wr(32'h20, 32'h12); wr(32'h28, 32'h2); wait_status(5, 0, "xcvr read");
    rd(32'h60, v); if (v != 32'hDEAD_BEEF) fail($sformatf("xcvr readback = %h", v));
    $display("reconfig window: write then read back through Avalon-MM with waitstates");

    $display("tb_bert_top PASS");
    $finish;
  end

endmodule
