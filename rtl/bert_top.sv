module bert_top #(
  parameter int W       = 32,
  parameter int RCFG_AW = 18
) (
  input  logic        hps_clk,
  input  logic        hps_resetn,
  input  logic        xcvr_refclk_p,
  input  logic        xcvr_refclk_n,
  output logic        tx_serial_p,
  output logic        tx_serial_n,
  input  logic        rx_serial_p,
  input  logic        rx_serial_n,

  input  logic [31:0] s_axi_awaddr,
  input  logic        s_axi_awvalid,
  output logic        s_axi_awready,
  input  logic [31:0] s_axi_wdata,
  input  logic [3:0]  s_axi_wstrb,
  input  logic        s_axi_wvalid,
  output logic        s_axi_wready,
  output logic [1:0]  s_axi_bresp,
  output logic        s_axi_bvalid,
  input  logic        s_axi_bready,
  input  logic [31:0] s_axi_araddr,
  input  logic        s_axi_arvalid,
  output logic        s_axi_arready,
  output logic [31:0] s_axi_rdata,
  output logic [1:0]  s_axi_rresp,
  output logic        s_axi_rvalid,
  input  logic        s_axi_rready
);

  localparam int PW = $clog2(W+1);

  // three clock domains: hps_clk (CSR, reconfig), xcvr_tx_clk (generator), xcvr_rx_clk (checker, window)
  logic xcvr_tx_clk, xcvr_rx_clk, pll_lock_phy;
  logic [W-1:0] prbs_tx, tx_data, rx_data;

  logic        bert_en_h, cnt_rst_h, loopback_en_h, hold_lock_h, meas_start_h, err_inject_h, snap_trig_h;
  logic        xcvr_wr_h, xcvr_rd_h;
  logic [1:0]  prbs_mode_h;
  logic [31:0] dwell_words_h, xcvr_wdata_h;
  logic [23:0] xcvr_addr_h;

  // ---- resets: async assert, sync deassert into each transceiver domain
  logic [1:0] rstn_t_s, rstn_x_s;
  logic       rstn_t, rstn_x;
  always_ff @(posedge xcvr_tx_clk or negedge hps_resetn)
    if (!hps_resetn) rstn_t_s <= '0; else rstn_t_s <= {rstn_t_s[0], 1'b1};
  always_ff @(posedge xcvr_rx_clk or negedge hps_resetn)
    if (!hps_resetn) rstn_x_s <= '0; else rstn_x_s <= {rstn_x_s[0], 1'b1};
  assign rstn_t = rstn_t_s[1];
  assign rstn_x = rstn_x_s[1];

  // ---- hps -> tx: quasi-static levels; error insertion as a toggle event
  logic [1:0] bert_en_t;
  logic [1:0] prbs_mode_t [1:0];
  logic       inj_tgl_h;
  logic [2:0] inj_tgl_t;
  always_ff @(posedge xcvr_tx_clk) begin
    bert_en_t      <= {bert_en_t[0], bert_en_h};
    prbs_mode_t[1] <= prbs_mode_t[0]; prbs_mode_t[0] <= prbs_mode_h;
  end
  always_ff @(posedge hps_clk or negedge hps_resetn)
    if (!hps_resetn) inj_tgl_h <= 1'b0; else if (err_inject_h) inj_tgl_h <= ~inj_tgl_h;
  always_ff @(posedge xcvr_tx_clk or negedge rstn_t)
    if (!rstn_t) inj_tgl_t <= '0; else inj_tgl_t <= {inj_tgl_t[1:0], inj_tgl_h};

  // ---- hps -> rx: quasi-static levels, events as toggles (a 1-cycle pulse can fall between rx edges)
  logic        cnt_tgl_h, meas_tgl_h;
  logic [1:0]  bert_en_x, hold_lock_x;
  logic [1:0]  prbs_mode_x [1:0];
  logic [31:0] dwell_x [1:0];
  logic [2:0]  cnt_tgl_x, meas_tgl_x;
  always_ff @(posedge xcvr_rx_clk) begin
    bert_en_x      <= {bert_en_x[0], bert_en_h};
    hold_lock_x    <= {hold_lock_x[0], hold_lock_h};
    prbs_mode_x[1] <= prbs_mode_x[0]; prbs_mode_x[0] <= prbs_mode_h;
    dwell_x[1]     <= dwell_x[0];     dwell_x[0]     <= dwell_words_h;
  end
  always_ff @(posedge xcvr_rx_clk or negedge rstn_x)
    if (!rstn_x) begin cnt_tgl_x <= '0; meas_tgl_x <= '0; end
    else begin cnt_tgl_x <= {cnt_tgl_x[1:0], cnt_tgl_h}; meas_tgl_x <= {meas_tgl_x[1:0], meas_tgl_h}; end
  wire cnt_rst_x    = cnt_tgl_x[2]  ^ cnt_tgl_x[1];
  wire meas_start_x = meas_tgl_x[2] ^ meas_tgl_x[1];

  // ---- datapath
  logic        aligned_x, cnt_valid_x, win_busy_x, win_done_x, win_invalid_x;
  logic [PW-1:0] err_pop_x;
  logic [63:0] bit_cnt_x, err_cnt_x, win_errs_x;
  logic [31:0] max_burst_x;

  prbs_gen #(.W(W)) u_prbs_gen (
    .clk(xcvr_tx_clk), .rst_n(rstn_t), .mode(prbs_mode_t[1]), .en(bert_en_t[1]), .data(prbs_tx)
  );
  // CTRL.err_inject flips bit 0 of one transmitted word: exactly one error on the wire
  assign tx_data = prbs_tx ^ W'(inj_tgl_t[2] ^ inj_tgl_t[1]);

  ber_counter #(.W(W)) u_ber_counter (
    .clk(xcvr_rx_clk), .rst_n(rstn_x), .rx_data(rx_data), .mode(prbs_mode_x[1]), .en(bert_en_x[1]),
    .cnt_rst(cnt_rst_x), .lol_hold(win_busy_x | hold_lock_x[1]), .aligned(aligned_x),
    .bit_cnt(bit_cnt_x), .err_cnt(err_cnt_x), .max_burst(max_burst_x),
    .cnt_valid(cnt_valid_x), .err_pop(err_pop_x)
  );

  ber_window #(.W(W)) u_ber_window (
    .clk(xcvr_rx_clk), .rst_n(rstn_x), .start(meas_start_x), .dwell_words(dwell_x[1]),
    .en(bert_en_x[1]), .aligned(aligned_x), .cnt_valid(cnt_valid_x), .err_pop(err_pop_x),
    .busy(win_busy_x), .done(win_done_x), .invalid(win_invalid_x), .win_errs(win_errs_x)
  );

  // ---- rx -> hps: status levels
  logic [1:0] pll_lock_s, aligned_s;
  always_ff @(posedge hps_clk) begin
    pll_lock_s <= {pll_lock_s[0], pll_lock_phy};
    aligned_s  <= {aligned_s[0], aligned_x};
  end

  // ---- window and counter-snapshot handshakes. Busy flags are set by the CSR write itself, so a
  // STATUS read issued after the write response can never see a stale "idle". Data crosses only
  // after the far side toggles back, when it is stable by construction.
  logic        win_tgl_x, snap_ack_x, snap_req_seen_x;
  logic [2:0]  win_tgl_s, snap_ack_s;
  logic [1:0]  snap_req_x;
  logic        snap_req_h, snap_busy_h, meas_busy_h, meas_invalid_h;
  logic [63:0] bit_snap_x, err_snap_x, bit_snap_h, err_snap_h, meas_err_h;
  logic [31:0] burst_snap_x, burst_snap_h;

  always_ff @(posedge xcvr_rx_clk or negedge rstn_x) begin
    if (!rstn_x) begin
      win_tgl_x       <= 1'b0;
      snap_req_x      <= '0;
      snap_req_seen_x <= 1'b0;
      snap_ack_x      <= 1'b0;
      bit_snap_x      <= '0;
      err_snap_x      <= '0;
      burst_snap_x    <= '0;
    end else begin
      if (win_done_x) win_tgl_x <= ~win_tgl_x;
      snap_req_x      <= {snap_req_x[0], snap_req_h};
      snap_req_seen_x <= snap_req_x[1];
      if (snap_req_x[1] ^ snap_req_seen_x) begin
        bit_snap_x   <= bit_cnt_x;
        err_snap_x   <= err_cnt_x;
        burst_snap_x <= max_burst_x;
        snap_ack_x   <= ~snap_ack_x;
      end
    end
  end

  always_ff @(posedge hps_clk or negedge hps_resetn) begin
    if (!hps_resetn) begin
      cnt_tgl_h      <= 1'b0;
      meas_tgl_h     <= 1'b0;
      meas_busy_h    <= 1'b0;
      meas_invalid_h <= 1'b0;
      meas_err_h     <= '0;
      win_tgl_s      <= '0;
      snap_req_h     <= 1'b0;
      snap_busy_h    <= 1'b0;
      snap_ack_s     <= '0;
      bit_snap_h     <= '0;
      err_snap_h     <= '0;
      burst_snap_h   <= '0;
    end else begin
      if (cnt_rst_h) cnt_tgl_h <= ~cnt_tgl_h;
      win_tgl_s <= {win_tgl_s[1:0], win_tgl_x};
      if (meas_start_h & ~meas_busy_h) begin
        meas_tgl_h  <= ~meas_tgl_h;
        meas_busy_h <= 1'b1;
      end else if (win_tgl_s[2] ^ win_tgl_s[1]) begin
        meas_err_h     <= win_errs_x;
        meas_invalid_h <= win_invalid_x;
        meas_busy_h    <= 1'b0;
      end
      snap_ack_s <= {snap_ack_s[1:0], snap_ack_x};
      if (snap_trig_h & ~snap_busy_h) begin
        snap_req_h  <= ~snap_req_h;
        snap_busy_h <= 1'b1;
      end else if (snap_ack_s[2] ^ snap_ack_s[1]) begin
        bit_snap_h   <= bit_snap_x;
        err_snap_h   <= err_snap_x;
        burst_snap_h <= burst_snap_x;
        snap_busy_h  <= 1'b0;
      end
    end
  end

  // ---- reconfiguration window: one Avalon-MM access per XCVR_CMD write, reconfig_clk = hps_clk.
  // GTS reconfiguration reads are pipelined: waitrequest accepts the read, readdatavalid
  // returns the data later (GTS PHY user guide 817660, Avalon MM interface signals).
  logic [RCFG_AW-1:0] rc_addr;
  logic               rc_read, rc_write, rc_wait, rc_rvalid, rc_pend;
  logic [31:0]        rc_wdata, rc_rdata, xcvr_rdata_h;

  always_ff @(posedge hps_clk or negedge hps_resetn) begin
    if (!hps_resetn) begin
      rc_read      <= 1'b0;
      rc_write     <= 1'b0;
      rc_addr      <= '0;
      rc_wdata     <= '0;
      rc_pend      <= 1'b0;
      xcvr_rdata_h <= '0;
    end else if (rc_pend) begin
      if (rc_rvalid) begin
        xcvr_rdata_h <= rc_rdata;
        rc_pend      <= 1'b0;
      end
    end else if (rc_read | rc_write) begin
      if (!rc_wait) begin
        rc_pend  <= rc_read;
        rc_read  <= 1'b0;
        rc_write <= 1'b0;
      end
    end else if (xcvr_wr_h | xcvr_rd_h) begin
      rc_addr  <= xcvr_addr_h[RCFG_AW-1:0];
      rc_wdata <= xcvr_wdata_h;
      rc_write <= xcvr_wr_h;
      rc_read  <= xcvr_rd_h & ~xcvr_wr_h;
    end
  end

  axi_csr u_axi_csr (
    .clk(hps_clk), .resetn(hps_resetn),
    .s_axi_awaddr(s_axi_awaddr), .s_axi_awvalid(s_axi_awvalid), .s_axi_awready(s_axi_awready),
    .s_axi_wdata(s_axi_wdata), .s_axi_wstrb(s_axi_wstrb), .s_axi_wvalid(s_axi_wvalid), .s_axi_wready(s_axi_wready),
    .s_axi_bresp(s_axi_bresp), .s_axi_bvalid(s_axi_bvalid), .s_axi_bready(s_axi_bready),
    .s_axi_araddr(s_axi_araddr), .s_axi_arvalid(s_axi_arvalid), .s_axi_arready(s_axi_arready),
    .s_axi_rdata(s_axi_rdata), .s_axi_rresp(s_axi_rresp), .s_axi_rvalid(s_axi_rvalid), .s_axi_rready(s_axi_rready),
    .bert_en(bert_en_h), .cnt_rst(cnt_rst_h), .loopback_en(loopback_en_h), .hold_lock(hold_lock_h),
    .prbs_mode(prbs_mode_h), .meas_start(meas_start_h), .err_inject(err_inject_h), .dwell_words(dwell_words_h), .snap_trig(snap_trig_h),
    .xcvr_addr(xcvr_addr_h), .xcvr_wdata(xcvr_wdata_h), .xcvr_wr(xcvr_wr_h), .xcvr_rd(xcvr_rd_h),
    .pll_lock(pll_lock_s[1]), .rx_aligned(aligned_s[1]), .meas_busy(meas_busy_h), .snap_busy(snap_busy_h),
    .xcvr_busy(rc_read | rc_write | rc_pend), .meas_invalid(meas_invalid_h),
    .bit_cnt(bit_snap_h), .err_cnt(err_snap_h), .max_burst(burst_snap_h), .meas_err(meas_err_h),
    .xcvr_rdata(xcvr_rdata_h), .dp_width(8'(W))
  );

  native_phy_xcvr #(.W(W), .RCFG_AW(RCFG_AW)) u_native_phy (
    .tx_pll_refclk(xcvr_refclk_p), .rx_cdr_refclk(xcvr_refclk_p), .reset(~hps_resetn),
    .tx_coreclkin(xcvr_tx_clk), .rx_coreclkin(xcvr_rx_clk),
    .tx_clkout(xcvr_tx_clk), .rx_clkout(xcvr_rx_clk),
    .tx_parallel_data(tx_data), .rx_parallel_data(rx_data),
    .tx_serial_data(tx_serial_p), .tx_serial_data_n(tx_serial_n),
    .rx_serial_data(rx_serial_p), .rx_serial_data_n(rx_serial_n),
    .rx_seriallpbken(loopback_en_h), .pll_locked(pll_lock_phy),
    .tx_ready(), .rx_ready(), .rx_is_lockedtodata(),
    .reconfig_clk(hps_clk), .reconfig_reset(~hps_resetn),
    .reconfig_address(rc_addr), .reconfig_read(rc_read), .reconfig_write(rc_write),
    .reconfig_writedata(rc_wdata), .reconfig_readdata(rc_rdata), .reconfig_readdatavalid(rc_rvalid),
    .reconfig_waitrequest(rc_wait)
  );

endmodule
