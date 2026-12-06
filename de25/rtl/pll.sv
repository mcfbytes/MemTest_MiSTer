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

// memtest.sv's `pll` on the DE25: de25_pll_core (de25/core_casc), outclk_0 clk_ram, outclk_1 clk_ram at
// SDRAM_CLK's phase; fixed Integer-N. Its reference is the framework's PLL_CASCCLK (pll_pix's 2970 MHz / 57), as
// the PSX core's: 101.605263 MHz. `por` (on CLK_50M) holds it in reset until 15 cycles after the release, and
// permit_cal (pll_pix's locked) lets it calibrate.

module pll
(
	input  wire refclk,     // PLL_CASCCLK
	input  wire rst,
	input  wire clk_fab,    // CLK_50M, for por
	input  wire permit_cal, // PLL_CASCLOCKED
	output wire outclk_0,
	output wire outclk_1,
	output wire locked
);

reg [3:0] por = 4'hF;
always @(posedge clk_fab) if (por != 4'd0) por <= por - 4'd1;

de25_pll_core pll_core(.refclk(refclk), .rst(rst | (por != 4'd0)), .permit_cal(permit_cal), .outclk_0(outclk_0),
	.outclk_1(outclk_1), .locked(locked));

endmodule

`default_nettype wire
