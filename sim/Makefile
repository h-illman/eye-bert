RTL := ../rtl
TB  := ../rtl/tb
IV  := iverilog -g2012
CORE := $(RTL)/prbs_gen.sv $(RTL)/ber_counter.sv $(RTL)/ber_window.sv $(RTL)/axi_csr.sv

# unit benches run at several datapath widths: W=1 is the bit-serial reference
all: prbs ber window stress axi top

prbs:
	for w in 1 8 32 64; do $(IV) -Ptb_prbs_gen.W=$$w -o tb_prbs_gen $(RTL)/prbs_gen.sv $(TB)/tb_prbs_gen.sv && vvp -n tb_prbs_gen || exit 1; done

ber:
	for w in 1 32; do $(IV) -Ptb_ber_counter.W=$$w -o tb_ber_counter $(RTL)/prbs_gen.sv $(RTL)/ber_counter.sv $(TB)/tb_ber_counter.sv && vvp -n tb_ber_counter || exit 1; done

window:
	$(IV) -o tb_ber_window $(RTL)/ber_window.sv $(TB)/tb_ber_window.sv && vvp -n tb_ber_window

stress:
	for w in 1 32; do $(IV) -Ptb_stress.W=$$w -o tb_stress $(RTL)/prbs_gen.sv $(RTL)/ber_counter.sv $(RTL)/ber_window.sv $(TB)/tb_stress.sv && vvp -n tb_stress || exit 1; done

axi:
	$(IV) -o tb_axi_csr $(RTL)/axi_csr.sv $(TB)/tb_axi_csr.sv && vvp -n tb_axi_csr

top:
	$(IV) -o tb_bert_top $(CORE) $(RTL)/bert_top.sv $(TB)/phy_bfm.sv $(TB)/tb_bert_top.sv && vvp -n tb_bert_top

lint:
	$(IV) -o lint_top $(CORE) $(RTL)/ip_stubs.sv $(RTL)/bert_top.sv -s bert_top

clean:
	rm -f tb_* lint_top *.vcd *.log

.PHONY: all prbs ber window stress axi top lint clean
