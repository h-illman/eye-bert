module axi_csr (
  input  logic        clk,
  input  logic        resetn,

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
  input  logic        s_axi_rready,

  output logic        bert_en,
  output logic        cnt_rst,
  output logic        loopback_en,
  output logic        hold_lock,
  output logic [1:0]  prbs_mode,
  output logic        meas_start,
  output logic        err_inject,
  output logic [31:0] dwell_words,
  output logic        snap_trig,
  output logic [23:0] xcvr_addr,
  output logic [31:0] xcvr_wdata,
  output logic        xcvr_wr,
  output logic        xcvr_rd,

  input  logic        pll_lock,
  input  logic        rx_aligned,
  input  logic        meas_busy,
  input  logic        snap_busy,
  input  logic        xcvr_busy,
  input  logic        meas_invalid,
  input  logic [63:0] bit_cnt,
  input  logic [63:0] err_cnt,
  input  logic [31:0] max_burst,
  input  logic [63:0] meas_err,
  input  logic [31:0] xcvr_rdata,
  input  logic [7:0]  dp_width
);

  localparam logic [7:0] VERSION = 8'd2;

  localparam logic [7:0] A_CTRL       = 8'h00;
  localparam logic [7:0] A_DWELL      = 8'h10;
  localparam logic [7:0] A_SNAP       = 8'h14;
  localparam logic [7:0] A_XCVR_ADDR  = 8'h20;
  localparam logic [7:0] A_XCVR_WDATA = 8'h24;
  localparam logic [7:0] A_XCVR_CMD   = 8'h28;
  localparam logic [7:0] A_STATUS     = 8'h40;
  localparam logic [7:0] A_BIT_LO     = 8'h44;
  localparam logic [7:0] A_BIT_HI     = 8'h48;
  localparam logic [7:0] A_ERR_LO     = 8'h4C;
  localparam logic [7:0] A_ERR_HI     = 8'h50;
  localparam logic [7:0] A_BURST      = 8'h54;
  localparam logic [7:0] A_MERR_LO    = 8'h58;
  localparam logic [7:0] A_MERR_HI    = 8'h5C;
  localparam logic [7:0] A_XCVR_RDATA = 8'h60;
  localparam logic [7:0] A_INFO       = 8'h64;

  logic [7:0]  waddr_q;
  logic [31:0] wdata_q, wv;
  logic [3:0]  wstrb_q;
  logic        wr_pend_a, wr_pend_d, do_write;

  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      s_axi_awready <= 1'b1;
      s_axi_wready  <= 1'b1;
      s_axi_bvalid  <= 1'b0;
      wr_pend_a     <= 1'b0;
      wr_pend_d     <= 1'b0;
      waddr_q       <= '0;
      wdata_q       <= '0;
      wstrb_q       <= '0;
    end else begin
      if (s_axi_awvalid & s_axi_awready) begin
        waddr_q       <= s_axi_awaddr[7:0];
        wr_pend_a     <= 1'b1;
        s_axi_awready <= 1'b0;
      end
      if (s_axi_wvalid & s_axi_wready) begin
        wdata_q      <= s_axi_wdata;
        wstrb_q      <= s_axi_wstrb;
        wr_pend_d    <= 1'b1;
        s_axi_wready <= 1'b0;
      end
      if (do_write) begin
        s_axi_bvalid <= 1'b1;
        wr_pend_a    <= 1'b0;
        wr_pend_d    <= 1'b0;
      end
      if (s_axi_bvalid & s_axi_bready) begin
        s_axi_bvalid  <= 1'b0;
        s_axi_awready <= 1'b1;
        s_axi_wready  <= 1'b1;
      end
    end
  end

  assign do_write    = wr_pend_a & wr_pend_d & ~s_axi_bvalid;
  assign s_axi_bresp = 2'b00;

  function automatic logic [31:0] strb_merge(logic [31:0] old, logic [31:0] nw, logic [3:0] strb);
    for (int i = 0; i < 4; i++) strb_merge[8*i +: 8] = strb[i] ? nw[8*i +: 8] : old[8*i +: 8];
  endfunction

  // W1P fields (cnt_rst, meas_start, err_inject, snap, xcvr_wr/rd) are single-cycle pulses and read back 0
  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      bert_en     <= 1'b0;
      cnt_rst     <= 1'b0;
      loopback_en <= 1'b0;
      hold_lock   <= 1'b0;
      prbs_mode   <= 2'b00;
      meas_start  <= 1'b0;
      err_inject  <= 1'b0;
      dwell_words <= 32'd31250;
      snap_trig   <= 1'b0;
      xcvr_addr   <= '0;
      xcvr_wdata  <= '0;
      xcvr_wr     <= 1'b0;
      xcvr_rd     <= 1'b0;
    end else begin
      cnt_rst    <= 1'b0;
      meas_start <= 1'b0;
      err_inject <= 1'b0;
      snap_trig  <= 1'b0;
      xcvr_wr    <= 1'b0;
      xcvr_rd    <= 1'b0;
      if (do_write) begin
        unique case (waddr_q)
          A_CTRL: begin
            wv = strb_merge({26'b0, prbs_mode, hold_lock, loopback_en, 1'b0, bert_en}, wdata_q, wstrb_q);
            bert_en     <= wv[0];
            cnt_rst     <= wv[1];
            loopback_en <= wv[2];
            hold_lock   <= wv[3];
            prbs_mode   <= wv[5:4];
            meas_start  <= wv[6];
            err_inject  <= wv[7];
          end
          A_DWELL:      dwell_words <= strb_merge(dwell_words, wdata_q, wstrb_q);
          A_SNAP:       snap_trig   <= wdata_q[0] & wstrb_q[0];
          A_XCVR_ADDR:  xcvr_addr   <= strb_merge({8'b0, xcvr_addr}, wdata_q, wstrb_q);
          A_XCVR_WDATA: xcvr_wdata  <= strb_merge(xcvr_wdata, wdata_q, wstrb_q);
          A_XCVR_CMD: begin
            xcvr_wr <= wdata_q[0] & wstrb_q[0];
            xcvr_rd <= wdata_q[1] & wstrb_q[0];
          end
          default: ;
        endcase
      end
    end
  end

  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      s_axi_arready <= 1'b1;
      s_axi_rvalid  <= 1'b0;
      s_axi_rdata   <= '0;
    end else begin
      if (s_axi_arvalid & s_axi_arready) begin
        s_axi_arready <= 1'b0;
        s_axi_rvalid  <= 1'b1;
        unique case (s_axi_araddr[7:0])
          A_CTRL:       s_axi_rdata <= {26'b0, prbs_mode, hold_lock, loopback_en, 1'b0, bert_en};
          A_DWELL:      s_axi_rdata <= dwell_words;
          A_SNAP:       s_axi_rdata <= '0;
          A_XCVR_ADDR:  s_axi_rdata <= {8'b0, xcvr_addr};
          A_XCVR_WDATA: s_axi_rdata <= xcvr_wdata;
          A_XCVR_CMD:   s_axi_rdata <= '0;
          A_STATUS:     s_axi_rdata <= {25'b0, meas_invalid, xcvr_busy, snap_busy, meas_busy, bert_en, rx_aligned, pll_lock};
          A_BIT_LO:     s_axi_rdata <= bit_cnt[31:0];
          A_BIT_HI:     s_axi_rdata <= bit_cnt[63:32];
          A_ERR_LO:     s_axi_rdata <= err_cnt[31:0];
          A_ERR_HI:     s_axi_rdata <= err_cnt[63:32];
          A_BURST:      s_axi_rdata <= max_burst;
          A_MERR_LO:    s_axi_rdata <= meas_err[31:0];
          A_MERR_HI:    s_axi_rdata <= meas_err[63:32];
          A_XCVR_RDATA: s_axi_rdata <= xcvr_rdata;
          A_INFO:       s_axi_rdata <= {16'b0, VERSION, dp_width};
          default:      s_axi_rdata <= 32'hDEAD_BEEF;
        endcase
      end
      if (s_axi_rvalid & s_axi_rready) begin
        s_axi_rvalid  <= 1'b0;
        s_axi_arready <= 1'b1;
      end
    end
  end

  assign s_axi_rresp = 2'b00;

endmodule
