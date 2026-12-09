# SPDX-License-Identifier: GPL-3.0-or-later
# MemTest's own constraints on the DE25-Nano, read after the shell's. de25_pll_core: outclk0 clk_ram, then de25/core_mhz's.
# de25_pll_vid (27 MHz video) is another IOPLL: its crossings with clk_ram are asynchronous, as on the DE10.
set mt_core [get_clocks -nowarn {*|emu|pll|pll_core|de25_pll_core_outclk*}]
set mt_vid  [get_clocks -nowarn {*|emu|pll2|pll_vid|de25_pll_vid_outclk*}]
if {[get_collection_size $mt_core] == 0 || [get_collection_size $mt_vid] == 0} {
	post_message -type critical_warning "memtest_DE25.sdc: no clock *|emu|pll|pll_core|de25_pll_core_outclk* or *|emu|pll2|pll_vid|de25_pll_vid_outclk*"
} else {
	set_clock_groups -asynchronous -group $mt_core -group $mt_vid
}

# first flops of memtest.sv's two-flop synchronisers into clk_ram (recfg, RESET, locked, the frequency gate)
set_false_path -to [get_registers -nowarn {*|emu|recfg_s[0]}]
set_false_path -to [get_registers -nowarn {*|emu|reset_s[0]}]
set_false_path -to [get_registers -nowarn {*|emu|gate_s[0]}]
set_false_path -to [get_registers -nowarn {*|emu|locked_s[0]}]
