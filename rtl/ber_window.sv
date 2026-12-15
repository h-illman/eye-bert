module ber_window #(
  parameter int W = 32
) (
  input  logic                   clk,
  input  logic                   rst_n,
  input  logic                   start,
  input  logic [31:0]            dwell_words,
  input  logic                   en,
  input  logic                   aligned,
  input  logic                   cnt_valid,
  input  logic [$clog2(W+1)-1:0] err_pop,
  output logic                   busy,
  output logic                   done,
  output logic                   invalid,
  output logic [63:0]            win_errs
);

  logic [31:0] left;

  // gated measurement: sum err_pop over exactly max(dwell_words,1) counted words, abort if lock or enable drops
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      busy     <= 1'b0;
      done     <= 1'b0;
      invalid  <= 1'b0;
      win_errs <= '0;
      left     <= '0;
    end else begin
      done <= 1'b0;
      if (!busy) begin
        if (start) begin
          win_errs <= '0;
          invalid  <= !(en && aligned);
          busy     <= en && aligned;
          done     <= !(en && aligned);
          left     <= (dwell_words == 0) ? 32'd1 : dwell_words;
        end
      end else if (!(en && aligned)) begin
        busy     <= 1'b0;
        done     <= 1'b1;
        invalid  <= 1'b1;
        win_errs <= '0;
      end else if (cnt_valid) begin
        win_errs <= win_errs + err_pop;
        left     <= left - 32'd1;
        if (left == 32'd1) begin
          busy <= 1'b0;
          done <= 1'b1;
        end
      end
    end
  end

endmodule
