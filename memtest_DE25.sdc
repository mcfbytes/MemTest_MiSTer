# SPDX-License-Identifier: GPL-3.0-or-later
# MemTest's own constraints on the DE25-Nano, read after the shell's. de25_pll_core: outclk0 62.5 MHz, outclk1 clk_2x (ddrlat).
# de25_pll_vid (27 MHz video) is another IOPLL: its crossings with clk_2x are asynchronous, as on the DE10.
set mt_core [get_clocks -nowarn {*|emu|pll|pll_core|de25_pll_core_outclk*}]
set mt_vid  [get_clocks -nowarn {*|emu|pll2|pll_vid|de25_pll_vid_outclk*}]
if {[get_collection_size $mt_core] == 0 || [get_collection_size $mt_vid] == 0} {
	post_message -type critical_warning "memtest_DE25.sdc: no clock *|emu|pll|pll_core|de25_pll_core_outclk* or *|emu|pll2|pll_vid|de25_pll_vid_outclk*"
} else {
	set_clock_groups -asynchronous -group $mt_core -group $mt_vid
}

# first flops of the two-flop synchronisers into clk_2x and the video clock (memtest.sv, the ddrlat controls)
set_false_path -to [get_registers -nowarn {*|emu|dl_run_s[0] *|emu|dl_port_s[0] *|emu|dl_vm_s[0] *|emu|dl_rst_s[0]}]
set_false_path -to [get_registers -nowarn {*|emu|dl_vm_v[0] *|emu|dl_port_v[0] *|emu|dl_page_v[0] *|emu|dl_page_v[1] *|emu|dl_page_v[2]}]
