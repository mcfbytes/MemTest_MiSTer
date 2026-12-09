// SPDX-License-Identifier: GPL-3.0-or-later
//============================================================================
//  pll.sv -- MemTest's SDRAM clocks on the DE25-Nano (de25/README.md)
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 3 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program.  If not, see <https://www.gnu.org/licenses/>.
//============================================================================

`default_nettype none

// memtest.sv's `pll` on the DE25: de25_pll_core (de25/core_mhz), outclk_0 clk_ram, outclk_1 clk_ram at
// SDRAM_CLK's phase; fixed Integer-N. `por` holds the IOPLL in reset until 15 reference cycles after the release.

module pll
(
	input  wire refclk,
	input  wire rst,
	output wire outclk_0,
	output wire outclk_1,
`ifdef MEMTEST_SNESCTL
	output wire outclk_2,
	output wire outclk_3,
`endif
	output wire locked
);

reg [3:0] por = 4'hF;
always @(posedge refclk) if (por != 4'd0) por <= por - 4'd1;

`ifdef MEMTEST_SNESCTL
// SNES's four outputs: clk_mem, CLK_VIDEO, clk_sys, and SDRAM_CLK on outclk_3
de25_pll_core pll_core(.refclk(refclk), .rst(rst | (por != 4'd0)), .outclk_0(outclk_0), .outclk_1(outclk_1),
	.outclk_2(outclk_2), .outclk_3(outclk_3), .locked(locked));
`else
de25_pll_core pll_core(.refclk(refclk), .rst(rst | (por != 4'd0)), .outclk_0(outclk_0), .outclk_1(outclk_1),
	.locked(locked));
`endif

endmodule

`default_nettype wire
