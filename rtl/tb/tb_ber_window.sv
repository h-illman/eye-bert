`timescale 1ns/1ps

module tb_ber_window;

  parameter int W = 32;
  localparam int CW = $clog2(W+1);

  logic          clk = 0;
  logic          rst_n;
  logic          start = 0, en = 1, aligned = 1, cnt_valid = 0, stim = 0;
  logic [31:0]   dwell = 0;
  logic [CW-1:0] err_pop = '0;
  logic          busy, done, invalid;
  logic [63:0]   win_errs;

  ber_window #(.W(W)) dut (
    .clk(clk), .rst_n(rst_n), .start(start), .dwell_words(dwell), .en(en), .aligned(aligned),
    .cnt_valid(cnt_valid), .err_pop(err_pop), .busy(busy), .done(done), .invalid(invalid), .win_errs(win_errs)
  );

  always #5 clk = ~clk;

  // counted words arrive ~75% of cycles, each with a random error count
  always @(negedge clk) begin
    cnt_valid = stim && ($urandom % 4 != 0);
    err_pop   = cnt_valid ? CW'($urandom % (W + 1)) : '0;
  end

  // reference: words and errors seen while the window is open
  longint words = 0, errs = 0;
  logic   done_d = 0;
  always @(posedge clk) if (busy && cnt_valid) begin words++; errs += err_pop; end
  always @(negedge clk) begin
    if (done && done_d)  begin $error("done longer than one cycle"); $fatal(1); end
    if (done && busy)    begin $error("done while busy"); $fatal(1); end
    done_d = done;
  end

  task automatic pulse_start(input logic [31:0] d);
    @(negedge clk);
    dwell = d;
    start = 1;
    @(negedge clk);
    start = 0;
  endtask

  task automatic wait_done(input string what);
    int n = 0;
    while (!done) begin
      @(negedge clk); n++;
      if (n > 10000) begin $error("%s: no done", what); $fatal(1); end
    end
  endtask

  task automatic window(input logic [31:0] d, input string what);
    longint want;
    want = (d == 0) ? 1 : d;
    words = 0; errs = 0;
    pulse_start(d);
    if (!busy) begin $error("%s: not busy after start", what); $fatal(1); end
    wait_done(what);
    if (invalid)          begin $error("%s: invalid", what); $fatal(1); end
    if (words != want)    begin $error("%s: %0d words, expected %0d", what, words, want); $fatal(1); end
    if (win_errs != errs) begin $error("%s: win_errs=%0d expected %0d", what, win_errs, errs); $fatal(1); end
    $display("%s: %0d words, win_errs=%0d", what, words, win_errs);
  endtask

  task automatic expect_abort(input string what);
    if (!done || !invalid || busy || win_errs != 0) begin
      $error("%s: done=%b invalid=%b busy=%b win_errs=%0d", what, done, invalid, busy, win_errs); $fatal(1);
    end
    $display("%s: invalid, win_errs=0", what);
  endtask

  initial begin
    logic [63:0] held;
    rst_n = 0;
    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1;
    stim = 1;
    repeat (5) @(negedge clk);

    window(1,    "dwell 1");
    window(2,    "dwell 2");
    window(1000, "dwell 1000");
    window(0,    "dwell 0 (as 1)");

    held = win_errs;
    repeat (50) @(negedge clk);
    if (win_errs != held || done) begin $error("result not held"); $fatal(1); end

    // start while busy is ignored: no restart, no extension
    words = 0; errs = 0;
    pulse_start(200);
    repeat (40) @(negedge clk);
    pulse_start(5);
    wait_done("restart");
    if (invalid || words != 200 || win_errs != errs) begin
      $error("start while busy: words=%0d win_errs=%0d errs=%0d", words, win_errs, errs); $fatal(1);
    end
    $display("start while busy ignored: %0d words, win_errs=%0d", words, win_errs);

    aligned = 0;
    pulse_start(100);
    expect_abort("not aligned at start");
    aligned = 1;
    window(10, "valid again");
    en = 0;
    pulse_start(100);
    expect_abort("not enabled at start");
    en = 1;

    pulse_start(1000);
    repeat (100) @(negedge clk);
    aligned = 0;
    @(negedge clk);
    expect_abort("aligned drops mid-window");
    aligned = 1;

    pulse_start(1000);
    repeat (100) @(negedge clk);
    en = 0;
    @(negedge clk);
    expect_abort("en drops mid-window");
    en = 1;

    window(1000, "dwell 1000 after aborts");

    $display("tb_ber_window PASS");
    $finish;
  end

endmodule
