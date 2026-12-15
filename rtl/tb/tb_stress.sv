`timescale 1ns/1ps

module tb_stress;

  parameter int W = 32;
  localparam int CW   = $clog2(W+1);
  localparam int MAXD = 128;

  logic clk = 0;
  always #5 clk = ~clk;

  logic              rst_n, gen_en, chk_en, cnt_rst, start;
  logic [1:0]        mode;
  logic [W-1:0]      gen, inj, rx;
  logic [MAXD-1:0]   dl = '0;  // bit-level delay line, oldest bit at dl[0]
  logic [W+MAXD-1:0] s;
  int                d;        // loopback delay in bits
  logic              aligned, cnt_valid, busy, done, invalid;
  logic [63:0]       bit_cnt, err_cnt, win_errs;
  logic [31:0]       max_burst, dwell;
  logic [CW-1:0]     err_pop;

  prbs_gen #(.W(W)) u_gen (.clk(clk), .rst_n(rst_n), .mode(mode), .en(gen_en), .data(gen));

  assign s  = {gen, dl};
  assign rx = s[MAXD-d +: W] ^ inj;
  always_ff @(posedge clk) if (gen_en) dl <= s[W+MAXD-1:W];

  ber_counter #(.W(W)) u_chk (
    .clk(clk), .rst_n(rst_n), .rx_data(rx), .mode(mode), .en(chk_en),
    .cnt_rst(cnt_rst), .lol_hold(busy), .aligned(aligned),
    .bit_cnt(bit_cnt), .err_cnt(err_cnt), .max_burst(max_burst),
    .cnt_valid(cnt_valid), .err_pop(err_pop)
  );

  ber_window #(.W(W)) u_win (
    .clk(clk), .rst_n(rst_n), .start(start), .dwell_words(dwell), .en(chk_en), .aligned(aligned),
    .cnt_valid(cnt_valid), .err_pop(err_pop), .busy(busy), .done(done), .invalid(invalid), .win_errs(win_errs)
  );

  // counters must equal the cnt_valid/err_pop stream since the last cnt_rst, every cycle
  longint nv = 0, sp = 0, wsum = 0;
  always @(posedge clk) begin
    if (cnt_rst)        begin nv = 0; sp = 0; end
    else if (cnt_valid) begin nv++; sp += err_pop; end
    if (busy && cnt_valid) wsum += err_pop;
  end
  always @(negedge clk) if (rst_n && (bit_cnt != W * nv || err_cnt != sp)) begin
    $error("invariant: bit_cnt=%0d W*valid=%0d err_cnt=%0d sum(err_pop)=%0d", bit_cnt, W * nv, err_cnt, sp);
    $fatal(1);
  end

  task automatic wait_aligned(input int max_cycles, input string what, output int n);
    n = 0;
    while (!aligned) begin
      @(negedge clk); n++;
      if (n > max_cycles) begin $error("%s: no lock in %0d cycles", what, max_cycles); $fatal(1); end
    end
  endtask

  task automatic wait_lol(input int max_cycles, input logic random, input string what, output int n);
    n = 0;
    while (aligned) begin
      @(negedge clk); n++;
      for (int j = 0; j < W; j++) inj[j] = random ? $urandom & 1 : 1'b1;
      if (n > max_cycles) begin $error("%s: no LOL in %0d cycles", what, max_cycles); $fatal(1); end
    end
  endtask

  task automatic run_window(input logic [31:0] dw, input logic random);
    @(negedge clk); dwell = dw; start = 1; wsum = 0;
    @(negedge clk); start = 0;
    while (!done) begin
      if (random) for (int j = 0; j < W; j++) inj[j] = $urandom & 1;
      if (!aligned) begin $error("lock lost inside window"); $fatal(1); end
      @(negedge clk);
    end
    inj = '0;
    if (invalid || win_errs != wsum) begin $error("window: invalid=%b win_errs=%0d expected %0d", invalid, win_errs, wsum); $fatal(1); end
  endtask

  function automatic int phase(input int p);
    case (p)
      0: return 0;   1: return 1;      2: return 5;      3: return 13;
      4: return 37;  5: return 63;     6: return W + 3;  default: return 2*W + 7;
    endcase
  endfunction

  initial begin
    logic [0:3*127-1] seq;
    logic [63:0]      saved;
    int               n, m, lo, hi;
    rst_n=0; gen_en=0; chk_en=0; inj='0; cnt_rst=0; start=0; dwell=0; mode=2'b00; d=37;
    repeat(4) @(negedge clk);
    rst_n=1; gen_en=1;

    // 1. PRBS7 period must be exactly 127 (prime, so any non-constant sequence repeating at 127 has period 127)
    for (int b = 0; b < 3*127; b += W) begin
      @(negedge clk);
      for (int j = 0; j < W && b + j < 3*127; j++) seq[b+j] = gen[j];
    end
    for (int i = 0; i < 2*127; i++)
      if (seq[i] !== seq[i+127]) begin $error("PRBS7 period != 127 at bit %0d", i); $fatal(1); end
    if (&seq[0:126] || ~|seq[0:126]) begin $error("PRBS7 sequence degenerate"); $fatal(1); end
    $display("W=%0d: PRBS7 period = 127 verified, sequence non-degenerate", W);

    // 2. lock from arbitrary bit phase against a free-running generator, all modes
    for (int md = 0; md < 3; md++) begin
      mode = md; lo = 1 << 30; hi = 0;
      for (int p = 0; p < 8; p++) begin
        chk_en=0; d=phase(p); repeat(5) @(negedge clk);
        chk_en=1;
        wait_aligned(300, "arbitrary-phase lock", n);
        lo = (n < lo) ? n : lo; hi = (n > hi) ? n : hi;
        saved = err_cnt; repeat(200) @(negedge clk);
        if (err_cnt != saved) begin $error("errors after lock, mode %0d phase %0d", md, d); $fatal(1); end
      end
      $display("mode %0d: locked from %0d bit phases in %0d..%0d cycles, error-free after", md, 8, lo, hi);
    end

    // 3. mode switch mid-run drops lock and relocks
    mode=2'b00; chk_en=0; d=37; repeat(5) @(negedge clk); chk_en=1;
    wait_aligned(300, "PRBS7 lock", n);
    repeat(100) @(negedge clk);
    mode=2'b10;
    n = 0;
    while (aligned) begin
      @(negedge clk); n++;
      if (n > 500) begin $error("mode switch did not drop lock"); $fatal(1); end
    end
    wait_aligned(300, "relock after mode switch", m);
    $display("mode switch PRBS7->PRBS31: LOL after %0d cycles, relock in %0d", n, m);

    // 4. cnt_rst clears all three counters in one edge without touching lock
    repeat(1000) @(negedge clk);
    inj = '0; inj[W-1] = 1'b1; @(negedge clk); inj = '0; @(negedge clk); inj[0] = 1'b1; @(negedge clk); inj = '0;
    repeat(5) @(negedge clk);
    if (err_cnt == 0 || max_burst == 0) begin $error("setup: no errors before cnt_rst"); $fatal(1); end
    cnt_rst=1; @(negedge clk); cnt_rst=0;
    if (!aligned) begin $error("cnt_rst dropped lock"); $fatal(1); end
    if (bit_cnt != 0 || err_cnt != 0 || max_burst != 0) begin
      $error("cnt_rst not atomic: bit=%0d err=%0d burst=%0d", bit_cnt, err_cnt, max_burst); $fatal(1);
    end
    repeat(100) @(negedge clk);
    if (err_cnt != 0 || bit_cnt == 0) begin $error("counting after cnt_rst"); $fatal(1); end
    $display("cnt_rst: counters cleared atomically, lock held");

    // 5. en toggle: lock drops, counters preserved, relock
    saved = bit_cnt;
    chk_en=0; repeat(50) @(negedge clk);
    if (aligned) begin $error("aligned high with en low"); $fatal(1); end
    if (bit_cnt < saved) begin $error("counters lost across en toggle"); $fatal(1); end
    chk_en=1;
    wait_aligned(300, "relock after en toggle", n);
    $display("en toggle: counters preserved, relock in %0d cycles", n);

    // 6. sustained 100% corruption -> LOL -> clean -> relock
    wait_lol(500, 0, "full corruption", n);
    inj='0;
    wait_aligned(300, "relock post-corruption", m);
    $display("full corruption: LOL after %0d cycles, relock in %0d", n, m);

    // 7. measurement window: clean, known errors, eye edge under lol_hold, not aligned
    run_window(1000, 0);
    if (win_errs != 0) begin $error("clean window counted %0d errors", win_errs); $fatal(1); end
    fork
      run_window(1000, 0);
      begin repeat(20) @(negedge clk); repeat(5) begin inj[W/2] = 1'b1; @(negedge clk); inj = '0; repeat(9) @(negedge clk); end end
    join
    if (win_errs != 5) begin $error("window counted %0d of 5 injected errors", win_errs); $fatal(1); end
    run_window(2000, 1);
    if (win_errs * 100 < 45 * 2000 * W || win_errs * 100 > 55 * 2000 * W) begin
      $error("eye-edge window: %0d errors in %0d bits", win_errs, 2000 * W); $fatal(1);
    end
    $display("window: clean 0 errors, 5/5 injected, eye edge %0d/%0d with lock held", win_errs, 2000 * W);
    wait_lol(500, 1, "after window", n);
    @(negedge clk); dwell = 100; start = 1;
    @(negedge clk); start = 0;
    if (!done || !invalid || busy) begin $error("window started without lock not invalid"); $fatal(1); end
    inj='0;
    wait_aligned(300, "relock after window", m);
    $display("window end under 50%% errors: LOL after %0d cycles, start while unlocked -> invalid, relock in %0d", n, m);

    $display("tb_stress PASS (W=%0d)", W);
    $finish;
  end

endmodule
