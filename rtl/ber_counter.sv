module ber_counter #(
  parameter int W           = 32,
  parameter int LOCK_THRESH = 64,
  parameter int LOL_THRESH  = 96
) (
  input  logic                   clk,
  input  logic                   rst_n,
  input  logic [W-1:0]           rx_data,
  input  logic [1:0]             mode,
  input  logic                   en,
  input  logic                   cnt_rst,
  input  logic                   lol_hold,
  output logic                   aligned,
  output logic [63:0]            bit_cnt,
  output logic [63:0]            err_cnt,
  output logic [31:0]            max_burst,
  output logic                   cnt_valid,
  output logic [$clog2(W+1)-1:0] err_pop
);

  localparam int CW         = $clog2(W+1);
  localparam int LOCK_WORDS = (LOCK_THRESH + W - 1) / W;
  localparam int LW         = $clog2(LOL_THRESH + 4*W + 1);  // level peaks below LOL_THRESH + 4W: never wraps
  localparam int P          = 1 << $clog2(W);

  // self-synchronizing checker: hunt by seeding history from rx, free-run when locked
  // recurrence b[n] = b[n-(N-M)] ^ b[n-N] for p(x) = x^N + x^M + 1; e = {word, history}, oldest bit at e[0]
  function automatic logic [W-1:0] predict(input logic [W+30:0] e, input int a, n, input logic free);
    for (int j = 0; j < W; j++) begin
      predict[j] = e[31+j-a] ^ e[31+j-n];
      if (free) e[31+j] = predict[j];  // locked: later bits chain on predictions, never on rx
    end
  endfunction

  // error-run summary of a bit segment; merge() is associative, so a log-depth tree covers the word
  typedef struct packed { logic [CW-1:0] len, pop, lead, trail, mx; } seg_t;

  function automatic seg_t merge(input seg_t l, r);
    merge.len   = l.len + r.len;
    merge.pop   = l.pop + r.pop;
    merge.lead  = (l.lead == l.len)  ? l.len + r.lead  : l.lead;
    merge.trail = (r.trail == r.len) ? r.len + l.trail : r.trail;
    merge.mx    = (l.mx > r.mx) ? l.mx : r.mx;
    if (l.trail + r.lead > merge.mx) merge.mx = l.trail + r.lead;
  endfunction

  function automatic seg_t summarize(input logic [W-1:0] m);
    logic [$bits(seg_t)-1:0] t [2*P];  // plain vectors: Icarus cannot index arrays of structs
    for (int i = 0; i < P; i++) t[P+i] = (i < W) ? {CW'(1), {4{CW'(m[i])}}} : '0;  // pad leaves are the identity
    for (int k = P - 1; k > 0; k--) t[k] = merge(t[2*k], t[2*k+1]);
    return t[1];
  endfunction

  logic [30:0]     hist;
  logic [W+30:0]   e, nx;
  logic [W-1:0]    pred, mm, mm_q;
  logic            v1, all_q;
  seg_t            s;
  logic [CW-1:0]   lead_q, trail_q, mx_q;
  logic [31:0]     cur_burst, run_in, burst;
  logic [LW-1:0]   lvl, lvl_nx;
  logic [$clog2(LOCK_WORDS+1)-1:0] match_cnt;

  always_comb begin
    e = {rx_data, hist};
    unique case (mode)
      2'b00:   pred = predict(e, 1, 7,  aligned);
      2'b01:   pred = predict(e, 1, 15, aligned);
      default: pred = predict(e, 3, 31, aligned);
    endcase
    mm = rx_data ^ pred;
    nx = {aligned ? pred : rx_data, hist};
  end

  assign s = summarize(mm_q);

  always_comb begin
    int l;
    l = int'(lvl) + 5 * int'(s.pop) - W;  // +4 per error, -1 per clean bit
    lvl_nx = (l < 0) ? '0 : LW'(l);
  end

  assign run_in = cur_burst + 32'(lead_q);
  assign burst  = all_q ? cur_burst + W : (run_in > 32'(mx_q) ? run_in : 32'(mx_q));

  // pipeline: rx -> mm_q (mismatch) -> err_pop/run summary -> counters
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      hist      <= '0;
      aligned   <= 1'b0;
      match_cnt <= '0;
      lvl       <= '0;
      mm_q      <= '0;
      v1        <= 1'b0;
      cnt_valid <= 1'b0;
      err_pop   <= '0;
      lead_q    <= '0;
      trail_q   <= '0;
      mx_q      <= '0;
      all_q     <= 1'b0;
      bit_cnt   <= '0;
      err_cnt   <= '0;
      max_burst <= '0;
      cur_burst <= '0;
    end else begin
      mm_q      <= mm;
      v1        <= en && aligned;
      cnt_valid <= v1;
      err_pop   <= v1 ? s.pop : '0;
      lead_q    <= s.lead;
      trail_q   <= s.trail;
      mx_q      <= s.mx;
      all_q     <= s.lead == CW'(W);

      if (cnt_rst) begin
        bit_cnt   <= '0;
        err_cnt   <= '0;
        max_burst <= '0;
        cur_burst <= '0;
      end else if (cnt_valid) begin
        bit_cnt   <= bit_cnt + W;
        err_cnt   <= err_cnt + err_pop;
        cur_burst <= all_q ? burst : 32'(trail_q);
        if (burst > max_burst) max_burst <= burst;
      end else begin
        cur_burst <= '0;  // a gap in counted words breaks any run
      end

      if (!en) begin
        aligned   <= 1'b0;
        match_cnt <= '0;
        lvl       <= '0;
      end else begin
        hist <= nx[W+30 -: 31];
        if (aligned) begin
          if (lol_hold) lvl <= '0;  // measurement window: errors are data, not loss of lock
          else if (lvl >= LOL_THRESH) begin
            aligned   <= 1'b0;
            match_cnt <= '0;
            lvl       <= '0;
          end else if (v1) lvl <= lvl_nx;
        end else if (|mm || ~|nx[W+30 -: 31])  match_cnt <= '0;  // all-zero history fits every recurrence: dead link
        else if (match_cnt == LOCK_WORDS - 1)  aligned   <= 1'b1;
        else                                   match_cnt <= match_cnt + 1'b1;
      end
    end
  end

endmodule
