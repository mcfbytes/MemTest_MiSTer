// SPDX-License-Identifier: GPL-3.0-or-later
//============================================================================
//  ddrlat_vid.sv -- ddrlat's picture: N64-sized frames showing the results RAM as hex (DDRLAT.md)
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

// On a 27 MHz clock: mode 0 640x480 at 59.94 Hz (858 x 525), mode 1 320x240 at 60.05 Hz (13.5 MHz, 858 x 262).
// A 40 x 34 grid of 8 x 7 cells on the 320 x 240 picture, doubled in mode 0: a header row, then 32 rows of 4 words.

module ddrlat_vid
(
	input  wire        clk,
	input  wire        mode,
	input  wire  [2:0] page,
	input  wire        bank,
	output reg  [10:0] raddr,
	input  wire [31:0] rdata,
	output reg         ce,
	output reg         hs,
	output reg         vs,
	output reg         de,
	output reg   [7:0] r,
	output reg   [7:0] g,
	output reg   [7:0] b
);

reg        m = 0, ce_t = 0;
reg  [9:0] hc = 0, vc = 0;
reg  [5:0] row = 0;
reg  [2:0] py = 0;

wire       pe    = ~m | ce_t;
wire [9:0] hact  = m ? 10'd320 : 10'd640;
wire [9:0] vact  = m ? 10'd240 : 10'd480;
wire [9:0] vtot  = m ? 10'd261 : 10'd524;
wire [9:0] hs_b  = m ? 10'd360 : 10'd656;
wire [9:0] vs_b  = m ? 10'd244 : 10'd489;
wire [9:0] vs_e  = m ? 10'd247 : 10'd495;
wire [8:0] bx    = m ? hc[8:0] : hc[9:1];
wire [5:0] col   = bx[8:3];
wire [2:0] px    = bx[2:0];
wire       act   = (hc < hact) && (vc < vact);

always @(posedge clk) begin
	ce_t <= ~ce_t;
	if (pe) begin
		if (hc == 10'd857) begin
			hc <= 0;
			if (vc == vtot) begin
				vc <= 0;
				m <= mode;
				row <= 0;
				py <= 0;
			end else begin
				vc <= vc + 1'd1;
				// a text line per picture line in mode 1, per two in mode 0
				if (m || vc[0]) begin
					if (py == 3'd6) begin py <= 0; row <= row + 1'd1; end
					else py <= py + 1'd1;
				end
			end
		end else hc <= hc + 1'd1;
	end
end

// stage 1: the cell's field and the RAM address
reg  [1:0] f1;      // 0 blank, 1 address digit, 2 value digit
reg  [2:0] n1, px1, py1;
reg [11:0] av1;
reg        h1, a1, act1, hs1, vs1, pe1;
reg  [1:0] w;
reg  [3:0] k;
always @(*) begin
	w = 0; k = 4'd8;
	if (col >= 6'd4 && col < 6'd40) begin
		if (col < 6'd13)      begin w = 2'd0; k = col - 6'd4;  end
		else if (col < 6'd22) begin w = 2'd1; k = col - 6'd13; end
		else if (col < 6'd31) begin w = 2'd2; k = col - 6'd22; end
		else                  begin w = 2'd3; k = col - 6'd31; end
	end
end

always @(posedge clk) begin
	act1 <= act; hs1 <= (hc >= hs_b) && (hc < hs_b + 10'd62); vs1 <= (vc >= vs_b) && (vc < vs_e); pe1 <= pe;
	px1 <= px; py1 <= py; h1 <= (row == 0); a1 <= (col < 6'd3);
	f1 <= 0; n1 <= 0;
	if (act && row < 6'd33) begin
		if (col < 6'd3) begin f1 <= 2'd1; n1 <= 3'd2 - col[2:0]; end
		else if (col >= 6'd4 && col < 6'd40 && k < 4'd8) begin f1 <= 2'd2; n1 <= 3'd7 - k[2:0]; end
	end
	av1 <= (row == 0) ? {3'd0, bank, 1'b0, page, 3'd0, m} : {1'b0, bank, page, row[4:0] - 5'd1, 2'b00};
	case (w)
		0: raddr <= (row == 0) ? {bank, 10'h002} : {bank, page, row[4:0] - 5'd1, w};
		1: raddr <= (row == 0) ? {bank, 10'h006} : {bank, page, row[4:0] - 5'd1, w};
		2: raddr <= (row == 0) ? {bank, 10'h004} : {bank, page, row[4:0] - 5'd1, w};
		3: raddr <= (row == 0) ? {bank, 10'h005} : {bank, page, row[4:0] - 5'd1, w};
	endcase
end

// stage 2: the RAM's word arrives
reg  [1:0] f2;
reg  [2:0] n2, px2, py2;
reg [11:0] av2;
reg        h2, a2, act2, hs2, vs2, pe2;
always @(posedge clk) begin
	f2 <= f1; n2 <= n1; px2 <= px1; py2 <= py1; av2 <= av1; h2 <= h1; a2 <= a1;
	act2 <= act1; hs2 <= hs1; vs2 <= vs1; pe2 <= pe1;
end

function [4:0] glyph(input [3:0] d, input [2:0] y);
	reg [29:0] gl;
	begin
		case (d)
			4'h0: gl = 30'b01110_10001_10001_10001_10001_01110;
			4'h1: gl = 30'b00100_01100_00100_00100_00100_01110;
			4'h2: gl = 30'b01110_10001_00010_00100_01000_11111;
			4'h3: gl = 30'b11110_00001_01110_00001_00001_11110;
			4'h4: gl = 30'b10010_10010_10010_11111_00010_00010;
			4'h5: gl = 30'b11111_10000_11110_00001_00001_11110;
			4'h6: gl = 30'b01110_10000_11110_10001_10001_01110;
			4'h7: gl = 30'b11111_00001_00010_00100_01000_01000;
			4'h8: gl = 30'b01110_10001_01110_10001_10001_01110;
			4'h9: gl = 30'b01110_10001_10001_01111_00001_01110;
			4'hA: gl = 30'b01110_10001_10001_11111_10001_10001;
			4'hB: gl = 30'b11110_10001_11110_10001_10001_11110;
			4'hC: gl = 30'b01111_10000_10000_10000_10000_01111;
			4'hD: gl = 30'b11110_10001_10001_10001_10001_11110;
			4'hE: gl = 30'b11111_10000_11110_10000_10000_11111;
			4'hF: gl = 30'b11111_10000_11110_10000_10000_10000;
		endcase
		glyph = (y < 3'd6) ? gl[29 - 5 * y -: 5] : 5'd0;
	end
endfunction

// stage 3: the pixel
wire [3:0] dig = (f2 == 2'd2) ? rdata[{n2, 2'b00} +: 4] : av2[{n2[1:0], 2'b00} +: 4];
wire [4:0] gr  = glyph(dig, py2);
wire       on  = (f2 != 0) && (px2 < 3'd5) && gr[3'd4 - px2];
always @(posedge clk) begin
	ce <= pe2;
	de <= act2;
	hs <= hs2;
	vs <= vs2;
	if (!act2) {r, g, b} <= 24'h000000;
	else if (!on) {r, g, b} <= 24'h101848;
	else if (h2) {r, g, b} <= 24'hFFE040;
	else if (a2) {r, g, b} <= 24'h40E0FF;
	else {r, g, b} <= 24'hFFFFFF;
end

endmodule

`default_nettype wire
