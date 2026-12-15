`timescale 1ns/1ps

module tb_ber_counter;

  parameter int W = 32;
  localparam int D  = 37;  // loopback delay in bits, deliberately not a multiple of W
  localparam int CW = $clog2(W+1);

  logic           clk = 0;
  logic           rst_n;
  logic [1:0]     mode = 2'b10;
  logic           en, cnt_rst = 0, lol_hold = 0, dead = 0;
  logic [W-1:0]   gen, inj = '0, rx;
  logic [D-1:0]   dl = '0;  // bit-level delay line, oldest bit at dl[0]
  logic [W+D-1:0] s;
  logic           aligned, cnt_valid;
  logic [63:0]    bit_cnt, err_cnt;
  logic [31:0]    max_burst;
  logic [CW-1:0]  err_pop;

  prbs_gen #(.W(W)) u_gen (.clk(clk), .rst_n(rst_n), .mode(mode), .en(en), .data(gen));

  assign s  = {gen, dl};
  assign rx = dead ? '0 : s[W-1:0] ^ inj;  // dead: link delivering all zeros
  always_ff @(posedge clk) if (en) dl <= s[W+D-1:W];

  ber_counter #(.W(W)) dut (
    .clk(clk), .rst_n(rst_n), .rx_data(rx), .mode(mode), .en(en),
    .cnt_rst(cnt_rst), .lol_hold(lol_hold), .aligned(aligned),
    .bit_cnt(bit_cnt), .err_cnt(err_cnt), .max_burst(max_burst),
    .cnt_valid(cnt_valid), .err_pop(err_pop)
  );

  always #5 clk = ~clk;

  // cnt_valid/err_pop must account for every counter update, every cycle
  longint nv = 0, sp = 0;
  always @(posedge clk) if (cnt_valid) begin nv++; sp += err_pop; end
  always @(negedge clk) begin
    if (rst_n && (bit_cnt != W * nv || err_cnt != sp)) begin
      $error("invariant: bit_cnt=%0d W*valid=%0d err_cnt=%0d sum(err_pop)=%0d", bit_cnt, W * nv, err_cnt, sp);
      $fatal(1);
    end
    if (!cnt_valid && err_pop != 0) begin $error("err_pop=%0d without cnt_valid", err_pop); $fatal(1); end
  end

  longint injected = 0;

  // flip stream bits at offsets i (pat[i]=1, i<n) counted from bit 0 of the next word
  task automatic corrupt(input logic [255:0] pat, input int n);
    for (int b = 0; b < n; b += W) begin
      @(negedge clk);
      for (int j = 0; j < W; j++) inj[j] = (b + j < n) ? pat[b+j] : 1'b0;
      for (int j = 0; j < W; j++) injected += inj[j];
    end
    @(negedge clk);
    inj = '0;
  endtask

  function automatic logic [255:0] run(input int off, len);
    run = '0;
    for (int i = off; i < off + len; i++) run[i] = 1'b1;
  endfunction

  task automatic expect_counts(input longint errs, input int burst, input string what);
    repeat (200) @(negedge clk);  // drain the pipeline and the loss-of-lock bucket
    if (!aligned)            begin $error("%s: lock lost", what); $fatal(1); end
    if (err_cnt != errs)     begin $error("%s: err_cnt=%0d expected %0d", what, err_cnt, errs); $fatal(1); end
    if (max_burst != burst)  begin $error("%s: max_burst=%0d expected %0d", what, max_burst, burst); $fatal(1); end
    $display("%s: err_cnt=%0d max_burst=%0d", what, err_cnt, max_burst);
  endtask

  initial begin
    int n;
    longint e0;
    rst_n = 0; en = 0;
    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1;
    @(negedge clk);
    en = 1;

    n = 0;
    while (!aligned) begin
      @(negedge clk); n++;
      if (n > 200) begin $error("no lock"); $fatal(1); end
    end
    $display("W=%0d: aligned %0d cycles after en through a %0d-bit loopback", W, n, D);

    repeat ((1_000_000 + W - 1) / W + 4) @(negedge clk);
    if (bit_cnt < 1_000_000) begin $error("bit_cnt=%0d after 1e6 bits", bit_cnt); $fatal(1); end
    if (err_cnt != 0)        begin $error("err_cnt=%0d in clean loopback", err_cnt); $fatal(1); end
    $display("clean run: bit_cnt=%0d err_cnt=0", bit_cnt);

    // singles at word start, word end, mid-word, and either side of a boundary
    corrupt(run(0, 1), 1);         repeat (5) @(negedge clk);
    corrupt(run(W-1, 1), W);       repeat (5) @(negedge clk);
    corrupt(run(W/2, 1), W);       repeat (5) @(negedge clk);
    corrupt(run(W-1, 1) | run(W+1, 1), W+2);
    expect_counts(5, 1, "single-bit injection");

    // burst inside one word, then one straddling a word boundary
    n = (W >= 32) ? 10 : 0;
    corrupt(run(n, 12), n + 12);
    expect_counts(17, 12, "mid-word burst");
    n = (W >= 10) ? W - 10 : 0;
    corrupt(run(n, 20), n + 20);
    expect_counts(37, 20, "straddling burst");

    // burst longer than two words: all-error words carry the run across boundaries
    lol_hold = 1;
    n = (W >= 4) ? W - 4 : 0;
    corrupt(run(n, 2*W + 40), n + 2*W + 40);
    expect_counts(37 + 2*W + 40, 2*W + 40, "multi-word burst (lol_hold)");
    lol_hold = 0;
    if (injected != err_cnt) begin $error("injected=%0d err_cnt=%0d", injected, err_cnt); $fatal(1); end

    // eye-edge conditions: ~50% bit errors, lock held, every error counted
    e0 = err_cnt;
    injected = 0;
    lol_hold = 1;
    for (int i = 0; i < 4096; i++) begin
      @(negedge clk);
      if (!aligned) begin $error("lock lost under lol_hold"); $fatal(1); end
      for (int j = 0; j < W; j++) inj[j] = $urandom & 1;
      for (int j = 0; j < W; j++) injected += inj[j];
    end
    @(negedge clk); inj = '0;
    repeat (4) @(negedge clk);
    if (!aligned) begin $error("lock lost under lol_hold"); $fatal(1); end
    if (err_cnt - e0 != injected) begin $error("held: err delta=%0d injected=%0d", err_cnt - e0, injected); $fatal(1); end
    if (injected * 100 < 45 * 4096 * W || injected * 100 > 55 * 4096 * W) begin
      $error("held: error fraction off (%0d of %0d)", injected, 4096 * W); $fatal(1);
    end
    $display("lol_hold, 50%% errors: lock held, %0d/%0d errors counted exactly", injected, 4096 * W);

    // same corruption without the hold must drop lock; clean stream relocks
    lol_hold = 0;
    n = 0;
    while (aligned) begin
      @(negedge clk); n++;
      for (int j = 0; j < W; j++) inj[j] = $urandom & 1;
      if (n > 500) begin $error("no LOL after lol_hold release"); $fatal(1); end
    end
    $display("hold released under 50%% errors: LOL after %0d cycles", n);
    inj = '0;
    n = 0;
    while (!aligned) begin
      @(negedge clk); n++;
      if (n > 200) begin $error("no relock"); $fatal(1); end
    end
    $display("corruption removed: relocked in %0d cycles", n);
    e0 = err_cnt;
    repeat (10000) @(negedge clk);
    if (err_cnt != e0) begin $error("errors after relock"); $fatal(1); end

    // all zeros satisfy every PRBS recurrence: a dead link must never read as locked and error-free
    dead = 1;
    repeat (500) @(negedge clk);
    for (int i = 0; i < 5000; i++) begin
      @(negedge clk);
      if (aligned) begin $error("locked on an all-zero link"); $fatal(1); end
    end
    dead = 0;
    n = 0;
    while (!aligned) begin
      @(negedge clk); n++;
      if (n > 200) begin $error("no relock after dead link"); $fatal(1); end
    end
    $display("all-zero link: lock dropped and never reacquired; live link relocked in %0d cycles", n);

    $display("tb_ber_counter PASS (W=%0d)", W);
    $finish;
  end

endmodule
