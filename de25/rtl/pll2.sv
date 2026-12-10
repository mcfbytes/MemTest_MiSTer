// SPDX-License-Identifier: GPL-3.0-or-later
//============================================================================
//  pll2.sv -- MemTest's video clock on the DE25-Nano (de25/README.md)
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

// memtest.sv's `pll2` on the DE25: de25_pll_vid (de25/vid_mhz), the DE10 vpll's 27 MHz video clock, on its own
// IOPLL so the picture does not depend on the SDRAM clock under test (de25/README.md, Clocks and resets).

module pll2
(
	input  wire refclk,    // emu's PLL_REFCLK: BF23 running from user mode
	input  wire rst,       // emu's PLL_REFRST
	input  wire clk_fab,   // emu's CLK_50M: its first edges are the fabric's release
	output wire outclk_0,
	output wire locked
);

wire clk_free;
de25_pll_vid pll_vid(.refclk(refclk), .rst(rst), .outclk_0(clk_free), .locked(locked));

// Stage 2 has no clock edge before the release: the gate opens on CLK_50M's second edge.
reg [1:0] rel = 2'b00;
always @(posedge clk_fab) rel <= {rel[0], 1'b1};
de25_clkgate gate_vid(.inclk(clk_free), .ena(rel[1]), .outclk(outclk_0));

endmodule

`default_nettype wire
