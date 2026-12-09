// SPDX-License-Identifier: GPL-3.0-or-later
//============================================================================
//  pll.sv -- ddrlat's clocks on the DE25-Nano (DDRLAT.md)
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

// memtest.sv's `pll` on the DE25 in the ddrlat build: de25_pll_core (de25/core_mhz) on CLK_50M, as the framework's
// de25/rtl/pll.sv with a second output: outclk_0 62.5 MHz, outclk_1 125 MHz (the core's DDR clock), one VCO.

module pll
(
	input  wire refclk,     // CLK_50M
	input  wire rst,
	output wire outclk_0,
	output wire outclk_1,
	output wire locked
);

// refclk has no edge before the release: por holds the IOPLL in reset until 15 cycles after it
reg [3:0] por = 4'hF;
always @(posedge refclk) if (por != 4'd0) por <= por - 4'd1;

de25_pll_core pll_core(.refclk(refclk), .rst(rst | (por != 4'd0)), .outclk_0(outclk_0), .outclk_1(outclk_1),
	.locked(locked));

endmodule

`default_nettype wire
