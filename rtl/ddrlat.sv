// SPDX-License-Identifier: GPL-3.0-or-later
//============================================================================
//  ddrlat.sv -- a DDRAM-shaped traffic bench: latency, write rate and N64-shaped mixes (DDRLAT.md)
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

// One in-order master, one command then one idle cycle, one read in flight. Port A is DDRAM, port B DDRAM2.
// Results go to a 2 x 1024-word RAM (bank = port) that the display reads on its own clock. Layout: DDRLAT.md.

module ddrlat #(
	parameter HAS_B = 1,      // DDRAM2 built
	parameter RW    = 20,     // region size, log2 words (8 MB)
	parameter N1B   = 16,     // P1 samples per length, log2
	parameter N2B   = 20,     // P2 writes, log2
	parameter N3B   = 12,     // P3 rounds, log2
	parameter N4B   = 12,     // P4 and P5 rounds, log2
	parameter SETB  = 24,     // P5 settle before way 0, log2 cycles
	parameter S_NUM = 92,     // A stream: S_NUM writes every S_DEN cycles (9.2 M/s at 125 MHz)
	parameter S_DEN = 1250,
	parameter TMOB  = 24      // watchdog, log2 cycles
)
(
	input  wire        clk,
	input  wire        rst,
	input  wire        start,     // pulse
	input  wire        port,      // 1 = B (DDRAM2)
	input  wire [11:0] in_w,
	input  wire [11:0] in_h,
	output reg         busy,
	output reg         fb_en,

	input  wire        rclk,
	input  wire [10:0] raddr,
	output reg  [31:0] rdata,

	input  wire        a_busy,
	output wire  [7:0] a_bc,
	output wire [28:0] a_addr,
	input  wire [63:0] a_dout,
	input  wire        a_dv,
	output wire        a_rd,
	output wire [63:0] a_din,
	output wire  [7:0] a_be,
	output wire        a_we,

	input  wire        b_busy,
	output wire  [7:0] b_bc,
	output wire [28:0] b_addr,
	input  wire [63:0] b_dout,
	input  wire        b_dv,
	output wire        b_rd,
	output wire [63:0] b_din,
	output wire  [7:0] b_be,
	output wire        b_we
);

localparam [28:0] R1 = 29'h0600_0000;  // byte 0x3000_0000: P1 and P4 reads (filled)
localparam [28:0] FB = 29'h0620_0000;  // byte 0x3100_0000: the published framebuffer (P5's A stream)
localparam [28:0] R2 = 29'h0640_0000;  // P2
localparam [28:0] R3 = 29'h0650_0000;  // P3
localparam [28:0] R4 = 29'h0660_0000;  // P4 colour
localparam [28:0] R5 = 29'h0670_0000;  // P4 Z
localparam [31:0] MAGIC = 32'hDD1A_0001;

localparam [RW:0] RSZ = 1 << RW;
localparam [RW:0] V2  = (N2B < RW) ? (1 << N2B) : RSZ;            // P2 words verified
localparam [RW:0] V4  = (N4B + 5 < RW) ? (1 << (N4B + 5)) : RSZ;  // P4 colour and Z words verified

localparam [3:0] T_FILL = 0, T_P1 = 1, T_P2S = 2, T_P2SV = 3, T_P2R = 4, T_P2RV = 5, T_P3 = 6, T_P4 = 7,
                 T_P4V = 8, T_P5 = 9, T_P5V = 10, T_DONE = 15;
localparam [3:0] S_INIT = 0, S_IDLE = 1, S_CLR = 2, S_HDR = 3, S_SETUP = 4, S_GAP = 5, S_PRES = 6, S_RDW = 7,
                 S_FLUSH = 8, S_DUMP = 9, S_HCOPY = 10, S_SETTLE = 11, S_DRAIN = 12, S_FIN = 13, S_END = 14;
localparam [1:0] TG_A = 0, TG_B = 1, TG_F = 2;

function [63:0] pat(input [28:0] a, input [31:0] s);
	pat = {~({3'b000, a} ^ s), {3'b000, a} + s};
endfunction

function [31:0] xs(input [31:0] x);
	reg [31:0] y;
	begin
		y = x ^ (x << 13);
		y = y ^ (y >> 17);
		xs = y ^ (y << 5);
	end
endfunction

function [8:0] p1len(input [2:0] i);
	case (i)
		0: p1len = 9'd1;   1: p1len = 9'd2;   2: p1len = 9'd4;   3: p1len = 9'd16;
		4: p1len = 9'd32;  5: p1len = 9'd96;  6: p1len = 9'd176; default: p1len = 9'd255;
	endcase
endfunction

// a random word offset in a region: lengths 2 and 4 aligned to their size, a long burst kept inside
function [RW-1:0] roff(input [31:0] r, input [8:0] len);
	reg [RW-1:0] o;
	begin
		o = r[RW-1:0];
		if (len == 9'd2) o[0] = 1'b0;
		if (len == 9'd4) o[1:0] = 2'b00;
		if (len > 9'd4 && {1'b0, o} > RSZ - 256) o[RW-1] = 1'b0;
		roff = o;
	end
endfunction

//------------------------------------------------------------------ sequencer state
reg   [3:0] st = S_INIT;
reg   [3:0] step;
reg   [2:0] li;
reg   [1:0] way;
reg         port_r;
reg  [31:0] seed, seed_ctr = 1, rng, rng_sv;
reg  [31:0] cnt;
reg   [6:0] sub;
reg  [28:0] l3;
reg  [RW-1:0] cptr, zptr;
reg  [15:0] runs = 0;
reg   [3:0] ecode;
reg  [11:0] i;
reg   [9:0] dbase;
reg  [11:0] w_r, h_r;
reg  [TMOB:0] wd;
reg   [1:0] h_pend = 0;
reg  [31:0] lat, t_first;
reg         timed;

// statistics of one unit (one 16-word record)
reg  [31:0] s_n, s_minf, s_maxf, s_minl, s_maxl, s_busy;
reg  [47:0] s_sumf, s_suml, s_tm;
reg  [31:0] rc;
reg         rstarted;
reg  [31:0] a_iss, a_lost, a_maxp, f_maxf, f_fullc;
reg  [10:0] apend;
reg  [11:0] s_acc;
reg         s_en;
reg         s_last;

//------------------------------------------------------------------ results RAM (bank = port)
reg         res_we;
reg  [10:0] res_wa;
reg  [31:0] res_wd;
reg  [31:0] res_mem[0:2047];
always @(posedge clk) if (res_we) res_mem[res_wa] <= res_wd;
always @(posedge rclk) rdata <= res_mem[raddr];

//------------------------------------------------------------------ P1 histograms, lengths 1, 2, 4
reg         h_we;
reg   [8:0] h_wa, h_ra;
reg  [31:0] h_wd, h_q;
reg  [31:0] h_mem[0:511];
always @(posedge clk) begin
	if (h_we) h_mem[h_wa] <= h_wd;
	h_q <= h_mem[h_ra];
end

//------------------------------------------------------------------ port A posted-write FIFO (P5 way 2)
reg  [10:0] f_wp = 0, f_wpd = 0, f_rp = 0;
reg [100:0] f_mem[0:1023];
reg [100:0] f_q;
wire        f_push;
wire        f_avail = (f_wpd != f_rp);
wire        f_pop   = f_avail & ~a_busy;
wire [10:0] f_rpn   = f_rp + {10'd0, f_pop};
wire [10:0] f_cnt   = f_wp - f_rp;
wire        f_full  = f_cnt[10];
wire        f_idle  = (f_wp == f_rp);
always @(posedge clk) begin
	f_q <= f_mem[f_rpn[9:0]];
	f_rp <= f_rpn;
	f_wpd <= f_wp;
end

//------------------------------------------------------------------ the master's presentation
reg         p_rd = 0, p_we = 0;
reg  [28:0] p_addr;
reg   [7:0] p_bc;
reg  [63:0] p_din;
reg   [7:0] p_be;
reg   [1:0] p_tgt;
reg   [8:0] p_len;
reg   [2:0] p_kind;   // 0 none, 1 P1 sample, 3 P3 read, 4 P4 RD4, 5 A stream write
reg  [31:0] p_salt;
reg   [8:0] beat;

wire a_free = f_idle;
wire pres_a = (p_tgt == TG_A) & a_free;
assign a_rd   = p_rd & pres_a;
assign a_we   = f_avail | (p_we & pres_a);
assign a_addr = f_avail ? f_q[100:72] : p_addr;
assign a_din  = f_avail ? f_q[71:8]   : p_din;
assign a_be   = f_avail ? f_q[7:0]    : p_be;
assign a_bc   = f_avail ? 8'd1        : p_bc;

wire tg_b = HAS_B && (p_tgt == TG_B);
assign b_rd   = p_rd & tg_b;
assign b_we   = p_we & tg_b;
assign b_addr = p_addr;
assign b_din  = p_din;
assign b_be   = p_be;
assign b_bc   = p_bc;

assign f_push = p_we & (p_tgt == TG_F) & ~f_full;
always @(posedge clk) if (f_push) f_mem[f_wp[9:0]] <= {p_addr, p_din, p_be};
always @(posedge clk) if (f_push) f_wp <= f_wp + 1'd1;

wire acc = (p_rd | p_we) & ((p_tgt == TG_A) ? (a_free & ~a_busy) :
                            (p_tgt == TG_B) ? ~b_busy : ~f_full);

//------------------------------------------------------------------ read return and data check
reg         rd_b;
wire        dv   = rd_b ? b_dv : a_dv;
wire [63:0] dout = rd_b ? b_dout : a_dout;
reg  [28:0] e_addr;
reg  [63:0] d_q, e_q;
reg         v_q = 0;
reg  [31:0] err_u, err_t;
always @(posedge clk) begin
	v_q <= 1'b0;
	if (st == S_RDW && dv) begin
		d_q <= dout;
		e_q <= pat(e_addr, p_salt);
		v_q <= 1'b1;
	end
end

wire [31:0] c5     = cnt - (V4 >> 7);
wire        is_col = (sub < 7'd16) || (sub > 7'd34 && sub < 7'd51);
wire [31:0] salt2s = seed ^ 32'h2222_0000;
wire [31:0] salt2r = seed ^ 32'h2222_1111;
wire [31:0] salt3  = seed ^ {cnt[23:0], 8'h33};
wire [31:0] salt4  = seed ^ 32'h4444_0000;
wire  [1:0] tg_eng = (step == T_P5 && way == 2'd2 && !port_r) ? TG_F : (port_r ? TG_B : TG_A);

// the next operation, chosen in S_GAP
reg         n_end, n_rd, n_we, n_rng, n_bound;
reg  [28:0] n_addr;
reg   [8:0] n_len;
reg  [63:0] n_din;
reg   [7:0] n_be;
reg   [2:0] n_kind;
reg  [31:0] n_salt;
reg  [RW-1:0] n_off;
always @(*) begin
	n_end = 0; n_rd = 0; n_we = 0; n_rng = 0; n_bound = 0;
	n_addr = 0; n_len = 9'd1; n_din = 0; n_be = 8'hFF; n_kind = 0; n_salt = seed; n_off = 0;
	case (step)
		T_FILL: if (cnt == (RSZ >> 7)) n_end = 1; else begin
			n_we = 1; n_len = 9'd128; n_addr = R1 + {cnt[21:0], 7'd0}; n_din = pat(n_addr, seed);
		end
		T_P1: if (cnt[N1B]) n_end = 1; else begin
			n_rd = 1; n_rng = 1; n_len = p1len(li); n_off = roff(rng, n_len); n_addr = R1 + n_off; n_kind = 3'd1;
		end
		T_P2S: if (cnt[N2B]) n_end = 1; else begin
			n_we = 1; n_off = cnt[RW-1:0]; n_addr = R2 + n_off; n_din = pat(n_addr, salt2s);
		end
		T_P2SV: if (cnt == (V2 >> 7)) n_end = 1; else begin
			n_rd = 1; n_len = 9'd128; n_addr = R2 + {cnt[21:0], 7'd0}; n_salt = salt2s;
		end
		T_P2R: if (cnt[N2B]) n_end = 1; else begin
			n_we = 1; n_rng = 1; n_off = roff(rng, 9'd1); n_addr = R2 + n_off; n_din = pat(n_addr, salt2r);
		end
		T_P2RV: if (cnt[N2B]) n_end = 1; else begin
			n_rd = 1; n_rng = 1; n_off = roff(rng, 9'd1); n_addr = R2 + n_off; n_salt = salt2r;
		end
		T_P3: if (sub == 0 && cnt[N3B]) n_end = 1; else if (sub[4]) begin
			n_rd = 1; n_len = 9'd4; n_addr = l3; n_salt = salt3; n_kind = 3'd3;
		end else begin
			// pass sub[3:2] writes two bytes of each word; the other six carry the inverse
			n_we = 1; n_rng = (sub == 0); n_off = roff(rng, 9'd4);
			n_addr = ((sub == 0) ? (R3 + n_off) : l3) + sub[1:0];
			n_be = 8'h03 << {sub[3:2], 1'b0};
			n_din = pat(n_addr, salt3) ^ ~{{8{n_be[7]}}, {8{n_be[6]}}, {8{n_be[5]}}, {8{n_be[4]}},
			                                {8{n_be[3]}}, {8{n_be[2]}}, {8{n_be[1]}}, {8{n_be[0]}}};
		end
		T_P4, T_P5: begin
			n_bound = (sub == 0);
			if (sub == 0 && cnt[N4B]) n_end = 1;
			else case (sub)
				7'd16, 7'd33, 7'd51, 7'd68: begin
					n_rd = 1; n_rng = 1; n_len = 9'd4; n_off = roff(rng, n_len); n_addr = R1 + n_off; n_kind = 3'd4;
				end
				7'd34: begin n_rd = 1; n_rng = 1; n_len = 9'd32; n_off = roff(rng, n_len); n_addr = R1 + n_off; end
				7'd69: begin n_rd = 1; n_rng = 1; n_len = 9'd96; n_off = roff(rng, n_len); n_addr = R1 + n_off; end
				default: begin
					n_we = 1;
					n_addr = is_col ? (R4 + cptr) : (R5 + zptr);
					n_din = pat(n_addr, salt4);
				end
			endcase
		end
		T_P4V, T_P5V: if (cnt == (V4 >> 6)) n_end = 1; else begin
			n_rd = 1; n_len = 9'd128; n_salt = salt4;
			n_addr = (cnt < (V4 >> 7)) ? (R4 + {cnt[21:0], 7'd0}) : (R5 + {c5[21:0], 7'd0});
		end
		default: n_end = 1;
	endcase
end

// stream write's address: 640 x 4 bytes a line (320 words), 4096-byte stride, 480 lines
reg   [8:0] s_x;
reg   [8:0] s_y;
wire [28:0] s_addr = FB + {11'd0, s_y, 9'd0} + {20'd0, s_x};
wire [63:0] s_dat  = {8'h00, s_y[7:0], s_x[7:0], 8'hFF, 8'h00, s_x[7:0], s_y[7:0], 8'h80};

// the stream's client queue (DDR3Mux's 1024-word VI FIFO): a tick adds one, a full queue loses it
wire        s_tick  = s_en && (s_acc + S_NUM >= S_DEN);
wire        s_take  = (st == S_PRES) && (p_kind == 3'd5) && acc;

always @(posedge clk) begin
	seed_ctr <= seed_ctr + 32'h9E37_79B9;
	res_we <= 1'b0;
	h_we <= 1'b0;

	// the data check, one cycle behind the beat
	if (v_q && d_q != e_q) begin
		err_u <= err_u + 1'd1;
		err_t <= err_t + 1'd1;
	end

	// the A stream generator and its queue
	if (s_en) s_acc <= (s_acc + S_NUM >= S_DEN) ? s_acc + S_NUM - S_DEN : s_acc + S_NUM;
	if (s_tick && !s_take) begin
		if (apend[10]) a_lost <= a_lost + 1'd1;
		else apend <= apend + 1'd1;
	end else if (!s_tick && s_take) apend <= apend - 1'd1;
	if ({21'd0, apend} > a_maxp) a_maxp <= {21'd0, apend};
	if ({21'd0, f_cnt} > f_maxf) f_maxf <= {21'd0, f_cnt};

	if (rst) begin
		st <= S_INIT;
		i <= 0;
		busy <= 1'b0;
		fb_en <= 1'b0;
		p_rd <= 1'b0;
		p_we <= 1'b0;
		s_en <= 1'b0;
	end else case (st)
		S_INIT: begin
			// both banks to zero after reset
			res_we <= 1'b1; res_wa <= i[10:0]; res_wd <= 0;
			i <= i + 1'd1;
			if (i[10:0] == 11'h7FF) st <= S_IDLE;
		end

		S_IDLE: if (start) begin
			busy <= 1'b1;
			port_r <= HAS_B ? port : 1'b0;
			seed <= seed_ctr | 32'd1;
			runs <= runs + 1'd1;
			w_r <= in_w;
			h_r <= in_h;
			ecode <= 0;
			err_t <= 0;
			i <= 0;
			st <= S_CLR;
		end

		S_CLR: begin
			res_we <= 1'b1; res_wa <= {port_r, i[9:0]}; res_wd <= 0;
			h_we <= 1'b1; h_wa <= i[8:0]; h_wd <= 0;
			i <= i + 1'd1;
			if (i[9:0] == 10'h3FF) begin i <= 0; st <= S_HDR; end
		end

		S_HDR: begin
			res_we <= 1'b1; res_wa <= {port_r, 6'd0, i[3:0]};
			case (i[3:0])
				0: res_wd <= MAGIC;
				1: res_wd <= {31'd0, port_r};
				2: res_wd <= {runs, 16'h0000};
				3: res_wd <= seed;
				4: res_wd <= {20'd0, w_r};
				5: res_wd <= {20'd0, h_r};
				6: res_wd <= 0;
				7: res_wd <= {30'd0, HAS_B != 0, 1'b1};
				8: res_wd <= 32'd640;
				9: res_wd <= 32'd480;
				10: res_wd <= RW;
				11: res_wd <= N1B;
				12: res_wd <= N2B;
				13: res_wd <= N3B;
				14: res_wd <= N4B;
				15: res_wd <= 32'd125;
			endcase
			i <= i + 1'd1;
			if (i[3:0] == 4'hF) begin step <= T_FILL; li <= 0; way <= 0; st <= S_SETUP; end
		end

		S_SETUP: begin
			// a program starts: the state word, its counters, and for a new unit its statistics
			res_we <= 1'b1; res_wa <= {port_r, 10'h002}; res_wd <= {runs, ecode, step, 1'b0, li, 2'b00, way};
			cnt <= 0; sub <= 0; cptr <= 0; zptr <= 0; rstarted <= 1'b0; rc <= 0;
			if (step == T_P2RV) rng <= rng_sv; else rng <= seed;
			if (step == T_P2R) rng_sv <= seed;
			if (step != T_P2SV && step != T_P2RV && step != T_P4V && step != T_P5V) begin
				s_n <= 0; s_minf <= 32'hFFFF_FFFF; s_maxf <= 0; s_sumf <= 0; s_minl <= 32'hFFFF_FFFF; s_maxl <= 0;
				s_suml <= 0; s_busy <= 0; s_tm <= 0; err_u <= 0;
				a_iss <= 0; a_lost <= 0; a_maxp <= 0; f_maxf <= 0; f_fullc <= 0;
			end
			apend <= 0; s_acc <= 0; s_x <= 0; s_y <= 0;
			s_en <= (step == T_P5) && (way != 2'd0);
			timed <= (step == T_P2S || step == T_P2R);
			st <= S_GAP;
		end

		S_GAP: begin
			wd <= 0;
			if (step == T_P4 || step == T_P5) rc <= rc + 1'd1;
			s_last <= 1'b0;
			if (s_en && apend != 0 && !s_last) begin
				// the stream's write takes this slot, the program the next one, so neither starves
				s_last <= 1'b1;
				p_we <= 1'b1; p_addr <= s_addr; p_din <= s_dat; p_be <= 8'hFF; p_bc <= 8'd1; p_len <= 9'd1;
				p_kind <= 3'd5; p_tgt <= (way == 2'd2) ? TG_F : TG_A; beat <= 0;
				if (s_x == 9'd319) begin s_x <= 0; s_y <= (s_y == 9'd479) ? 9'd0 : s_y + 1'd1; end
				else s_x <= s_x + 1'd1;
				st <= S_PRES;
			end else begin
				if (n_bound) begin
					if (rstarted) begin
						s_n <= s_n + 1'd1;
						s_sumf <= s_sumf + rc;
						if (rc < s_minf) s_minf <= rc;
						if (rc > s_maxf) s_maxf <= rc;
					end
					rstarted <= 1'b1;
					rc <= 32'd1;
				end
				if (n_end) begin
					s_en <= 1'b0;
					st <= S_FLUSH;
					i <= 0;
				end else begin
					p_rd <= n_rd; p_we <= n_we; p_addr <= n_addr; p_din <= n_din; p_be <= n_be;
					p_bc <= n_len[7:0]; p_len <= n_len; p_kind <= n_kind; p_salt <= n_salt;
					p_tgt <= (n_rd && tg_eng == TG_F) ? TG_A : tg_eng;
					beat <= 0;
					if (n_rng) rng <= xs(rng);
					if (step == T_P3 && sub == 0) l3 <= n_addr;
					// counters: cnt counts samples, writes, bursts or rounds; sub steps a round
					case (step)
						T_P3: if (sub == 7'd16) begin sub <= 0; cnt <= cnt + 1'd1; end else sub <= sub + 1'd1;
						T_P4, T_P5: begin
							if (sub == 7'd69) begin sub <= 0; cnt <= cnt + 1'd1; end else sub <= sub + 1'd1;
							if (n_we && is_col) cptr <= cptr + 1'd1;
							if (n_we && !is_col) zptr <= zptr + 1'd1;
						end
						default: cnt <= cnt + 1'd1;
					endcase
					st <= S_PRES;
				end
			end
			if (timed && !n_end) s_tm <= s_tm + 1'd1;
		end

		S_PRES: begin
			wd <= wd + 1'd1;
			if (step == T_P4 || step == T_P5) rc <= rc + 1'd1;
			if (timed) s_tm <= s_tm + 1'd1;
			if (acc) begin
				if (p_kind == 3'd5) a_iss <= a_iss + 1'd1;
				if (timed) s_n <= s_n + 1'd1;
				if (p_rd) begin
					p_rd <= 1'b0;
					rd_b <= (p_tgt == TG_B);
					e_addr <= p_addr;
					lat <= 32'd1;
					st <= S_RDW;
				end else if (beat == p_len - 1'd1) begin
					p_we <= 1'b0;
					st <= S_GAP;
				end else begin
					beat <= beat + 1'd1;
					p_din <= pat(p_addr + beat + 1'd1, seed);
				end
			end else begin
				if (timed) s_busy <= s_busy + 1'd1;
				if (p_tgt == TG_F) f_fullc <= f_fullc + 1'd1;
				if (wd[TMOB]) begin ecode <= 4'd1; p_rd <= 1'b0; p_we <= 1'b0; st <= S_FIN; end
			end
		end

		S_RDW: begin
			lat <= lat + 1'd1;
			if (step == T_P4 || step == T_P5) rc <= rc + 1'd1;
			if (dv) begin
				e_addr <= e_addr + 1'd1;
				if (beat == 0) t_first <= lat;
				beat <= beat + 1'd1;
				if (beat == p_len - 1'd1) begin
					st <= S_GAP;
					if (p_kind == 3'd1 || p_kind == 3'd3) begin
						s_n <= s_n + 1'd1;
						s_sumf <= s_sumf + ((beat == 0) ? lat : t_first);
						if (((beat == 0) ? lat : t_first) < s_minf) s_minf <= (beat == 0) ? lat : t_first;
						if (((beat == 0) ? lat : t_first) > s_maxf) s_maxf <= (beat == 0) ? lat : t_first;
					end
					if (p_kind == 3'd1 || p_kind == 3'd3 || p_kind == 3'd4) begin
						s_suml <= s_suml + lat;
						if (lat < s_minl) s_minl <= lat;
						if (lat > s_maxl) s_maxl <= lat;
					end
					if (p_kind == 3'd1 && li < 3'd3) begin
						// histogram: read now, add one two cycles on (samples are at least 3 cycles apart)
						h_ra <= {li[1:0], (lat > 32'd126) ? 7'd127 : lat[6:0]};
						h_pend <= 2'd1;
					end
				end
			end
			if (lat[TMOB]) begin ecode <= 4'd2; st <= S_FIN; end
		end

		S_FLUSH: begin
			// the data check and the histogram finish before the record is written
			i <= i + 1'd1;
			if (i[2:0] == 3'd4) begin
				i <= 0;
				case (step)
					T_FILL: begin step <= T_P1; st <= S_SETUP; end
					T_P1: begin dbase <= 10'h080 + {3'd0, li, 4'd0}; st <= S_DUMP; end
					T_P2S: begin step <= T_P2SV; st <= S_SETUP; end
					T_P2SV: begin dbase <= 10'h010; st <= S_DUMP; end
					T_P2R: begin step <= T_P2RV; st <= S_SETUP; end
					T_P2RV: begin dbase <= 10'h020; st <= S_DUMP; end
					T_P3: begin dbase <= 10'h030; st <= S_DUMP; end
					T_P4: begin step <= T_P4V; st <= S_SETUP; end
					T_P4V: begin dbase <= 10'h040; st <= S_DUMP; end
					T_P5: st <= S_DRAIN;
					T_P5V: begin dbase <= 10'h050 + {6'd0, way, 4'd0}; st <= S_DUMP; end
					default: st <= S_FIN;
				endcase
			end
		end

		S_DRAIN: if (f_idle) begin step <= T_P5V; st <= S_SETUP; end

		S_DUMP: begin
			res_we <= 1'b1; res_wa <= {port_r, dbase + {6'd0, i[3:0]}};
			case (i[3:0])
				0: res_wd <= {4'h0, step, 13'd0, li, 6'd0, way};
				1: res_wd <= s_n;
				2: res_wd <= err_u;
				3: res_wd <= s_minf;
				4: res_wd <= s_maxf;
				5: res_wd <= s_sumf[31:0];
				6: res_wd <= {16'd0, s_sumf[47:32]};
				7: res_wd <= s_minl;
				8: res_wd <= s_maxl;
				9: res_wd <= s_suml[31:0];
				10: res_wd <= {16'd0, s_suml[47:32]};
				11: res_wd <= (step == T_P5V) ? a_iss : s_busy;
				12: res_wd <= (step == T_P5V) ? a_lost : s_tm[31:0];
				13: res_wd <= (step == T_P5V) ? a_maxp : {16'd0, s_tm[47:32]};
				14: res_wd <= f_maxf;
				15: res_wd <= f_fullc;
			endcase
			i <= i + 1'd1;
			if (i[3:0] == 4'hF) begin
				i <= 0;
				if (step == T_P1 && li < 3'd3) st <= S_HCOPY;
				else st <= S_FIN;
			end
		end

		S_HCOPY: begin
			// bin i - 2: its address two cycles back, the RAM's output register one
			h_ra <= {li[1:0], i[6:0]};
			if (i >= 12'd2) begin
				res_we <= 1'b1; res_wa <= {port_r, 10'h100 + {1'b0, li[1:0], 7'd0} + i[9:0] - 10'd2}; res_wd <= h_q;
			end
			i <= i + 1'd1;
			if (i == 12'd129) begin i <= 0; st <= S_FIN; end
		end

		S_SETTLE: begin
			cnt <= cnt + 1'd1;
			if (cnt[SETB]) begin step <= T_P5; way <= 0; st <= S_SETUP; end
		end

		S_FIN: begin
			// after a record, or an error: the next program, or the end of the run
			i <= 0;
			if (ecode != 0) begin
				fb_en <= 1'b0;
				step <= T_DONE;
			end
			case ((ecode != 0) ? T_DONE : step)
				T_P1: if (li == 3'd7) begin step <= T_P2S; st <= S_SETUP; end else begin li <= li + 1'd1; st <= S_SETUP; end
				T_P2SV: begin step <= T_P2R; st <= S_SETUP; end
				T_P2RV: begin step <= T_P3; st <= S_SETUP; end
				T_P3: begin step <= T_P4; st <= S_SETUP; end
				T_P4V: begin fb_en <= 1'b1; cnt <= 0; st <= S_SETTLE; end
				T_P5V: if (way == 2'd2) begin fb_en <= 1'b0; step <= T_DONE; st <= S_FIN; end
				       else begin way <= way + 1'd1; step <= T_P5; st <= S_SETUP; end
				default: begin
					// done: the total of data errors, then the state word
					res_we <= 1'b1; res_wa <= {port_r, 10'h006}; res_wd <= err_t;
					st <= S_END;
				end
			endcase
		end

		S_END: begin
			res_we <= 1'b1; res_wa <= {port_r, 10'h002}; res_wd <= {runs, ecode, T_DONE, 8'h00};
			busy <= 1'b0;
			st <= S_IDLE;
		end

		default: st <= S_IDLE;
	endcase

	// the histogram's add, two cycles after its read address
	if (h_pend == 2'd1) h_pend <= 2'd2;
	else if (h_pend == 2'd2) begin
		h_we <= 1'b1; h_wa <= h_ra; h_wd <= h_q + 1'd1; h_pend <= 2'd0;
	end
end

endmodule

`default_nettype wire
