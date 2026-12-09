derive_pll_clocks
derive_clock_uncertainty

set_clock_groups -exclusive -group [get_clocks { *|vpll|vpll_inst|altera_pll_i|*[*].*|divclk}]

# ddrlat (memtest.sv): first flops of the two-flop synchronisers into clk_2x and the video clock; FB_EN is a level
set_false_path -to [get_registers {*|emu|dl_run_s[0] *|emu|dl_port_s[0] *|emu|dl_vm_s[0] *|emu|dl_rst_s[0]}]
set_false_path -to [get_registers {*|emu|dl_vm_v[0] *|emu|dl_port_v[0] *|emu|dl_page_v[0] *|emu|dl_page_v[1] *|emu|dl_page_v[2]}]
set_false_path -from [get_registers {*|emu|ddrlat:ddrlat|fb_en}]
