// tester_snes.sv: MemTest's tester on SNES_MiSTer's SDRAM controller (sdram_snes.sv), driven as SNES.sv drives it.
// Traffic A-D, the display and how to read a failure: README.md, "DE25-Nano: the SNES-controller tester".

module tester_snes
#(
	parameter        TW        = 23,        // word-index bits per channel: 23 = 16 MB each (ch0 banks 0/1, ch1 banks 2/3)
	parameter  [3:0] PHASES    = 4'b1111,   // bit1 B, bit2 C, bit3 D; A (fill and verify) always runs
	parameter        B_LOG2    = 20,        // B: groups per loop
	parameter        C_CLKS    = 21477273,  // C: length in clk_sys (1 s)
	parameter        D_PLAY    = 21477273,  // D: play-shaped part, clk_sys (1 s)
	parameter        D_P1      = 21477273,  // D: the pause with no command at all, one per loop in turn: 1, 4, 16 s
	parameter        D_P2      = 85909092,
	parameter        D_P3      = 343636368,
	parameter        W64       = 1374545,   // 64 ms in clk_sys, for the refresh count
	parameter        LINE      = 1364,      // S-CPU line, clk_sys (MCLK)
	parameter        RWIN      = 40,        // its refresh window
	parameter        RSTEP     = 8,         // D: clk_sys between the window's re-reads, one REFRESH each
	parameter        DL_PLOG2  = 12,        // A: the download pauses every 2**DL_PLOG2 words (idle refresh)
	parameter        INIT_CLKS = 4096       // clk_sys from rst_n to the first request
)
(
	input         clk,      // clk_mem, 4 x clk_sys
	input         clk_sys,
`ifdef MISTER_DE25
	input         clk_ph,   // SDRAM_CLK at its phase (sdram_snes.sv)
`endif
	input         rst_n,

	input  [1:0]  sz,       // unused: the controller addresses chip 0's 32 MB
	input  [1:0]  chip,

	output reg [31:0] passcount = 0,
	output reg [31:0] failcount = 0, // wrong bytes in A, B and C
	output reg [31:0] dfail = 0,     // wrong bytes in D
	output reg  [3:0] failphase = 0, // sticky: bit0 A, bit1 B, bit2 C, bit3 D
	output reg  [3:0] dflags = 0,    // sticky, D: bit0 after the 1 s pause, bit1 4 s, bit2 16 s, bit3 the play part
	output reg [15:0] rfs64 = 0,     // D: refreshes in the last 64 ms of play-shaped traffic, BCD
	output reg  [1:0] phase = 0,     // 0 A, 1 B, 2 C, 3 D

	output        DRAM_CLK,
	inout  [15:0] DRAM_DQ,
	output [12:0] DRAM_ADDR,
	output        DRAM_LDQM,DRAM_UDQM,
	output        DRAM_WE_N,
	output        DRAM_CAS_N,
	output        DRAM_RAS_N,
	output        DRAM_CS_N,
	output        DRAM_BA_0,
	output        DRAM_BA_1
);

localparam [TW-1:0] LAST = {TW{1'b1}};
localparam [22:0]   LOWM = (23'd1 << (TW - 1)) - 23'd1;

// word index -> word address: the top bit is the bank bit (address bit 23), the rest are the low bits
function [22:0] wmap(input [TW-1:0] i);
	wmap = {i[TW-1], 22'd0} | ({{(23 - TW){1'b0}}, i} & LOWM);
endfunction

function [63:0] xs(input [63:0] x);
	reg [63:0] v;
	begin
		v = x ^ (x << 13);
		v = v ^ (v >> 7);
		xs = v ^ (v << 17);
	end
endfunction

function [15:0] bcd_inc(input [15:0] v);
	integer i;
	reg c;
	begin
		bcd_inc = v;
		c = (v != 16'h9999);
		for(i = 0; i < 4; i = i + 1) if(c) begin
			if(v[i*4 +: 4] == 4'd9) bcd_inc[i*4 +: 4] = 4'd0;
			else begin
				bcd_inc[i*4 +: 4] = v[i*4 +: 4] + 4'd1;
				c = 1'b0;
			end
		end
	end
endfunction

/////////////////////////////////////////////////////////////////////////////////
// The controller, wired as SNES.sv wires it (download block and muxes of 3ac236a). init: !reset into clk_mem.

reg         sd_init = 1;
always @(posedge clk) sd_init <= ~rst_n;

reg         rst_sys = 1;
always @(posedge clk_sys) rst_sys <= ~rst_n;

reg  [23:0] addr0_r = 0, addr1_r = 0;
reg  [15:0] din1_r = 0;
reg         rd0_r = 0, word0_r = 0, rd1_r = 0, wr1_r = 0, word1_r = 0, rfs1_r = 0;
wire [15:0] dout0, dout1;

reg         cart_download = 0;
reg         ioctl_wr = 0;
reg  [23:0] ioctl_addr = 0;
reg  [15:0] ioctl_dout = 0;

reg  [23:0] sdram_download_addr = 0;
reg  [15:0] sdram_download_data = 0;
reg         sdram_download_wr = 0;
reg         sdram_download_en = 0;
reg   [1:0] dl_rfs = 0;
reg   [5:0] dl_idle = 0;
reg         dl_idle_rfs = 0;
reg   [1:0] dl_hold = 0;
reg         dl_wr_pend = 0;
wire        dl_wr = (ioctl_wr | dl_wr_pend) & ~|dl_hold;
wire        dl_refresh = dl_rfs[1] | dl_idle_rfs;
always @(posedge clk_sys) begin
	dl_rfs <= {dl_rfs[0], cart_download & ioctl_wr & ~|dl_hold};
	dl_idle_rfs <= 0;
	if (|dl_hold) dl_hold <= dl_hold - 1'd1;
	if (~cart_download | ioctl_wr) dl_idle <= 0;
	else begin
		dl_idle <= dl_idle + 1'd1;
		if (&dl_idle) begin
			dl_idle_rfs <= 1;
			dl_hold <= 3;
		end
	end
	if (ioctl_wr & |dl_hold) dl_wr_pend <= 1;
	else if (dl_wr) dl_wr_pend <= 0;
end

always @(posedge clk) begin
	if (ioctl_wr) begin
		sdram_download_addr <= ioctl_addr;
		sdram_download_data <= ioctl_dout;
	end
	sdram_download_wr <= dl_wr;
	sdram_download_en <= cart_download;
end

sdram_snes sdram
(
	.SDRAM_DQ   (DRAM_DQ),
	.SDRAM_A    (DRAM_ADDR),
	.SDRAM_DQML (DRAM_LDQM),
	.SDRAM_DQMH (DRAM_UDQM),
	.SDRAM_BA   ({DRAM_BA_1, DRAM_BA_0}),
	.SDRAM_nCS  (DRAM_CS_N),
	.SDRAM_nWE  (DRAM_WE_N),
	.SDRAM_nRAS (DRAM_RAS_N),
	.SDRAM_nCAS (DRAM_CAS_N),
	.SDRAM_CLK  (DRAM_CLK),
	.SDRAM_CKE  (),

	.init       (sd_init),
	.clk        (clk),
`ifdef MISTER_DE25
	.clk_ph     (clk_ph),
`endif

	.addr0      (sdram_download_en ? sdram_download_addr : addr0_r),
	.din0       (sdram_download_en ? sdram_download_data : 16'd0),
	.dout0      (dout0),
	.rd0        (sdram_download_en ? dl_refresh : rd0_r),
	.wr0        (sdram_download_en ? sdram_download_wr : 1'b0),
	.word0      (sdram_download_en | word0_r),

	.addr1      (addr1_r),
	.din1       (din1_r),
	.dout1      (dout1),
	.rd1        (rd1_r),
	.wr1        (wr1_r),
	.rfs1       (sdram_download_en ? dl_refresh : rfs1_r),
	.word1      (word1_r),

	.sni_addr   (25'd0),
	.sni_din    (16'd0),
	.sni_dout   (),
	.sni_wr_req (1'b0),
	.sni_rd_req (1'b0),
	.sni_word   (1'b0),
	.sni_ready  ()
);

/////////////////////////////////////////////////////////////////////////////////
// Expected data: a hash of {channel, word} and the loop's seed (no shadow memory), one clk_sys behind its key.

reg  [31:0] seed = 32'h1234_5678;
reg  [23:0] wkey;
wire [15:0] hw, h0, h1;
tester_snes_hash hash_w(.clk(clk_sys), .key(wkey), .seed(seed), .h(hw));
tester_snes_hash hash_0(.clk(clk_sys), .key({1'b0, addr0_r[23:1]}), .seed(seed), .h(h0));
tester_snes_hash hash_1(.clk(clk_sys), .key({1'b1, addr1_r[23:1]}), .seed(seed), .h(h1));

/////////////////////////////////////////////////////////////////////////////////
// The loop. Requests rise on clk_sys edges from clk_sys registers, one clk_sys high, as the core's.
// ch0 reads at most every 2 clk_sys and always on a new word unless it is a refresh-window re-read.

localparam [2:0] P_DL = 3'd0, P_F1 = 3'd1, P_VA = 3'd2, P_B = 3'd3, P_C = 3'd4, P_DP = 3'd5, P_DW = 3'd6, P_VD = 3'd7;
// check tags: A, B, C, D play part, D verify after pause 0/1/2
localparam [2:0] T_A = 3'd0, T_B = 3'd1, T_C = 3'd2, T_DP = 3'd3, T_D0 = 3'd4;

reg         run = 0;
reg  [31:0] wait_cnt = 0;
reg   [2:0] ph = P_DL;
reg         drain = 0;
reg  [31:0] t = 0;
reg  [TW-1:0] w0 = 0, w1 = 0;
reg         w0_done = 0, w1_done = 0;
reg   [2:0] j = 0;          // ch1 group step, 0-5
reg [B_LOG2:0] grp = 0;
reg  [23:0] ba = 0;          // ch1 group's byte address (bank 2)
reg   [2:0] gc = 0;          // A: clk_sys since the last download write
reg   [7:0] dl_pause = 0;
reg  [10:0] lc = 0;          // S-CPU line position
reg   [7:0] rs = 0;          // D: window re-read spacing
reg  [31:0] w64 = 0;
reg  [15:0] rfs_cnt = 0;
reg   [1:0] pidx = 0;        // D: this loop's pause
reg         gap6 = 0;        // A: this loop's download gap, 4 or 6 clk_sys
reg  [22:0] last0 = 0;       // the last ch0 word requested
reg  [63:0] rng = 64'h9E3779B97F4A7C15;
reg  [63:0] rng2 = 64'hD1B54A32D192ED03; // ch1's addresses

// launched with a request: valid, byte access, odd byte, inverted data (ch1), tag
reg         q0v = 0, q0b = 0, q0o = 0;
reg   [2:0] q0t = 0;
reg         q1v = 0, q1b = 0, q1o = 0, q1i = 0;
reg   [2:0] q1t = 0;

wire [22:0] rw0_raw = wmap(rng[TW-1:0]);
wire [22:0] rw0     = (rw0_raw == last0) ? (rw0_raw ^ 23'd1) : rw0_raw;
// D: the play part touches rows with row bits 12:11 = 0 only; the others keep data by REFRESH alone
wire [22:0] rd0_raw = wmap(rng[TW-1:0]) & ~23'h1800;
wire [22:0] rdw0    = (rd0_raw == last0) ? (rd0_raw ^ 23'd1) : rd0_raw;
wire [23:0] ba_next = {wmap(rng2[TW-1:0]) & ~23'h400000, rng2[63]};
wire [23:0] bd_next = {wmap(rng2[TW-1:0]) & ~23'h401800, rng2[63]};
// a bank-2 word in another row than ba's: a read of it opens a new row
wire [22:0] bb_raw  = wmap(rng2[TW-1:0]) & ~23'h400000;
wire [23:0] bb      = {(bb_raw[12:0] == ba[13:1]) ? (bb_raw ^ 23'd1) : bb_raw, rng2[63]};
wire  [7:0] hb      = ba[0] ? hw[15:8] : hw[7:0];
wire [31:0] d_pause = (pidx == 0) ? D_P1 : (pidx == 1) ? D_P2 : D_P3;

reg   [2:0] nph;
always_comb begin
	case(ph)
		P_DL:    nph = P_F1;
		P_F1:    nph = P_VA;
		P_VA:    nph = PHASES[1] ? P_B : PHASES[2] ? P_C : PHASES[3] ? P_DP : P_DL;
		P_B:     nph = PHASES[2] ? P_C : PHASES[3] ? P_DP : P_DL;
		P_C:     nph = PHASES[3] ? P_DP : P_DL;
		P_DP:    nph = P_DW;
		P_DW:    nph = P_VD;
		default: nph = P_DL;
	endcase
end

always_comb begin
	case(ph)
		P_DL:    wkey = {1'b0, wmap(w0)};
		P_F1:    wkey = {1'b1, wmap(w1)};
		default: wkey = {1'b1, ba[23:1]};
	endcase
end

// one ch0 read: word, new address, tag
task ch0_rd(input w, input [23:0] a, input [2:0] tg);
	begin
		rd0_r <= 1; word0_r <= w; addr0_r <= a; last0 <= a[23:1];
		q0v <= 1; q0b <= ~w; q0o <= a[0]; q0t <= tg;
	end
endtask

// one ch1 byte op of a group on ba: write ~H, read another row, read ba, write H, read another row, read ba
task ch1_grp(input [2:0] step, input [2:0] tg);
	begin
		word1_r <= 0;
		case(step)
			0, 3: begin
				addr1_r <= ba; wr1_r <= 1; din1_r <= {8'h00, (step == 3) ? hb : ~hb};
			end
			1, 4: begin
				addr1_r <= bb; rd1_r <= 1;
				q1v <= 1; q1b <= 1; q1o <= bb[0]; q1i <= 0; q1t <= tg;
			end
			default: begin
				addr1_r <= ba; rd1_r <= 1;
				q1v <= 1; q1b <= 1; q1o <= ba[0]; q1i <= (step == 2); q1t <= tg;
			end
		endcase
	end
endtask

always @(posedge clk_sys) begin
	rng      <= xs(rng);
	rng2     <= xs(rng2);
	rd0_r    <= 0;
	rd1_r    <= 0;
	wr1_r    <= 0;
	ioctl_wr <= 0;
	q0v      <= 0;
	q1v      <= 0;
	t        <= t + 1'd1;

	if(!run) begin
		rfs1_r <= 0;
		wait_cnt <= wait_cnt + 1'd1;
		if(wait_cnt >= INIT_CLKS) begin
			run <= 1;
			t <= 0;
			cart_download <= 1;
		end
	end
	else if(drain) begin
		rfs1_r <= 0;
		// 16 clk_sys between phases: checks finish; the download's last refresh and its enable fall
		if(t == 8) begin
			cart_download <= 0;
			ba <= ba_next;
		end
		if(t == 16) begin
			drain <= 0;
			t <= 0;
			ph <= nph;
			w0 <= 0; w1 <= 0; w0_done <= 0; w1_done <= 0;
			j <= 0; grp <= 0; gc <= 0; lc <= 0; rs <= 0; w64 <= 0; rfs_cnt <= 0;
			if(nph == P_DL) begin
				passcount <= passcount + 1'd1;
				seed <= seed + 32'h9E3779B9;
				gap6 <= ~gap6;
				pidx <= (pidx == 2) ? 2'd0 : pidx + 1'd1;
				cart_download <= 1;
			end
		end
	end
	else case(ph)
		// A: a cart download of ch0's 16 MB as SNES.sv's download block sees it, a write every 4 or 6 clk_sys
		P_DL: begin
			if(dl_pause != 0) dl_pause <= dl_pause - 1'd1;
			else if(gc == 0 && t > 4) begin
				ioctl_wr <= 1;
				ioctl_addr <= {wmap(w0), 1'b0};
				ioctl_dout <= hw;
				last0 <= wmap(w0);
				w0 <= w0 + 1'd1;
				if(&w0[DL_PLOG2-1:0]) dl_pause <= 8'd64 + {5'd0, rng[2:0]};
				if(w0 == LAST) begin drain <= 1; t <= 0; end
			end
			gc <= (gc == (gap6 ? 3'd5 : 3'd3)) ? 3'd0 : gc + 1'd1;
		end

		// A: ch1's 16 MB, a word write every 2 clk_sys, as the WRAM clear writes
		P_F1: if(t[0]) begin
			wr1_r <= 1; word1_r <= 1; addr1_r <= {wmap(w1), 1'b0}; din1_r <= hw;
			w1 <= w1 + 1'd1;
			if(w1 == LAST) begin drain <= 1; t <= 0; end
		end

		// A, and D after its pause: both channels' words read back, ch0 on even clk_sys, ch1 on odd (never paired)
		P_VA, P_VD: begin
			if(!t[0] && !w0_done) begin
				ch0_rd(1, {wmap(w0), 1'b0}, (ph == P_VA) ? T_A : T_D0 + pidx);
				w0 <= w0 + 1'd1;
				if(w0 == LAST) w0_done <= 1;
			end
			if(t[0] && !w1_done) begin
				rd1_r <= 1; word1_r <= 1; addr1_r <= {wmap(w1), 1'b0};
				q1v <= 1; q1b <= 0; q1o <= 0; q1i <= 0; q1t <= (ph == P_VA) ? T_A : T_D0 + pidx;
				w1 <= w1 + 1'd1;
				if(w1 == LAST) w1_done <= 1;
			end
			if(w0_done && w1_done) begin drain <= 1; t <= 0; end
		end

		// B: every 4 clk_sys a ch0 read paired with ch1's group step (read+write: M6/M8; read+read, a new row in each
		// bank: tRRD), and an unpaired ch0 read between
		P_B: begin
			if(t[1:0] == 0) begin
				ch0_rd(rng[40], {rw0, rng[41]}, T_B);
				ch1_grp(j, T_B);
				j <= (j == 5) ? 3'd0 : j + 1'd1;
				if(j == 5) begin
					ba <= ba_next;
					grp <= grp + 1'd1;
					if(grp == (1 << B_LOG2) - 1) begin drain <= 1; t <= 0; end
				end
			end
			if(t[1:0] == 2) ch0_rd(rng[40], {rw0, rng[41]}, T_B);
		end

		// C: SA-1-shaped: ch0 every 2 clk_sys on new words; ch1 one clk_sys before a ch0 read, every 8; S-CPU refresh
		// windows, with a re-read (a REFRESH) only where no ch1 command is near
		P_C: begin
			lc <= (lc == LINE - 1) ? 11'd0 : lc + 1'd1;
			rfs1_r <= (lc < RWIN);
			if(!t[0]) begin
				if(lc < RWIN && (t[2:0] == 4 || t[2:0] == 6) && rng[43:42] == 0)
					ch0_rd(1, {last0, 1'b0}, T_C);
				else
					ch0_rd(rng[40], {rw0, rng[41]}, T_C);
			end
			if(t[2:0] == 1) begin
				ch1_grp(j, T_C);
				j <= (j == 5) ? 3'd0 : j + 1'd1;
				if(j == 5) ba <= ba_next;
			end
			// ends between groups: no byte is left inverted
			if(t >= C_CLKS - 1 && t[2:0] == 2 && j == 0) begin drain <= 1; t <= 0; end
		end

		// D: play-shaped traffic on a quarter of the rows; REFRESH only from the S-CPU window (RWIN / RSTEP re-reads
		// a line); then the pause with no command, then P_VD
		P_DP: begin
			lc <= (lc == LINE - 1) ? 11'd0 : lc + 1'd1;
			rs <= (lc == LINE - 1 || rs == RSTEP - 1) ? 8'd0 : rs + 1'd1;
			rfs1_r <= (lc < RWIN);
			if(lc < RWIN) begin
				if(rs == 0) begin
					ch0_rd(1, {last0, 1'b0}, T_DP);
					rfs_cnt <= bcd_inc(rfs_cnt);
				end
			end
			else begin
				if(!lc[0]) ch0_rd(rng[40], {rdw0, rng[41]}, T_DP);
				if(lc[2:0] == 1 && lc >= RWIN + 8 && lc < LINE - 8) begin
					rd1_r <= 1; word1_r <= 0; addr1_r <= bd_next;
					q1v <= 1; q1b <= 1; q1o <= bd_next[0]; q1i <= 0; q1t <= T_DP;
				end
			end
			w64 <= w64 + 1'd1;
			if(w64 == W64 - 1) begin
				w64 <= 0;
				rfs64 <= rfs_cnt;
				rfs_cnt <= (lc < RWIN && rs == 0) ? 16'h0001 : 16'h0000;
			end
			if(t == D_PLAY - 1) begin drain <= 1; t <= 0; end
		end

		P_DW: begin
			rfs1_r <= 0;
			if(t >= d_pause - 1) begin drain <= 1; t <= 0; end
		end

		default: ;
	endcase

	phase <= (ph <= P_VA) ? 2'd0 : (ph == P_B) ? 2'd1 : (ph == P_C) ? 2'd2 : 2'd3;

	if(rst_sys) begin
		run <= 0;
		wait_cnt <= 0;
		drain <= 0;
		ph <= P_DL;
		t <= 0;
		w0 <= 0; w1 <= 0; w0_done <= 0; w1_done <= 0;
		j <= 0; grp <= 0; gc <= 0; dl_pause <= 0; lc <= 0; rs <= 0; w64 <= 0; rfs_cnt <= 0;
		pidx <= 0;
		gap6 <= 0;
		seed <= 32'h1234_5678;
		rng <= 64'h9E3779B97F4A7C15;
		rng2 <= 64'hD1B54A32D192ED03;
		passcount <= 0;
		rfs64 <= 0;
		cart_download <= 0;
		rfs1_r <= 0;
	end
end

/////////////////////////////////////////////////////////////////////////////////
// Checks: ch0's word at the 2nd clk_sys edge after its request (M8), ch1's at the 3rd (M12), as the core latches them.

reg         c0v_1 = 0, c0b_1 = 0, c0o_1 = 0, c0v_2 = 0, c0b_2 = 0, c0o_2 = 0;
reg   [2:0] c0t_1 = 0, c0t_2 = 0;
reg  [15:0] s0 = 0, e0 = 0;
reg         c1v_1 = 0, c1b_1 = 0, c1o_1 = 0, c1i_1 = 0, c1v_2 = 0, c1b_2 = 0, c1o_2 = 0, c1i_2 = 0;
reg         c1v_3 = 0, c1b_3 = 0, c1o_3 = 0, c1i_3 = 0;
reg   [2:0] c1t_1 = 0, c1t_2 = 0, c1t_3 = 0;
reg  [15:0] s1 = 0, e1 = 0;
reg   [1:0] n0 = 0, n1 = 0;
reg   [2:0] t0 = 0, t1 = 0;

function [1:0] nbad(input [15:0] got, input [15:0] exp, input b, input o);
	begin
		if(b) nbad = (got[7:0] != (o ? exp[15:8] : exp[7:0])) ? 2'd1 : 2'd0;
		else  nbad = {1'b0, got[7:0] != exp[7:0]} + {1'b0, got[15:8] != exp[15:8]};
	end
endfunction

always @(posedge clk_sys) begin
	// ch0: launched at E, sampled at E+2, compared at E+3
	{c0v_1, c0b_1, c0o_1, c0t_1} <= {q0v, q0b, q0o, q0t};
	{c0v_2, c0b_2, c0o_2, c0t_2} <= {c0v_1, c0b_1, c0o_1, c0t_1};
	s0 <= dout0;
	e0 <= h0;
	n0 <= c0v_2 ? nbad(s0, e0, c0b_2, c0o_2) : 2'd0;
	t0 <= c0t_2;

	// ch1: launched at E, sampled at E+3, compared at E+4
	{c1v_1, c1b_1, c1o_1, c1i_1, c1t_1} <= {q1v, q1b, q1o, q1i, q1t};
	{c1v_2, c1b_2, c1o_2, c1i_2, c1t_2} <= {c1v_1, c1b_1, c1o_1, c1i_1, c1t_1};
	{c1v_3, c1b_3, c1o_3, c1i_3, c1t_3} <= {c1v_2, c1b_2, c1o_2, c1i_2, c1t_2};
	s1 <= dout1;
	e1 <= h1;
	n1 <= c1v_3 ? nbad(s1, e1 ^ {16{c1i_3}}, c1b_3, c1o_3) : 2'd0;
	t1 <= c1t_3;
end

wire [2:0] fa = ((t0 < T_DP) ? {1'b0, n0} : 3'd0) + ((t1 < T_DP) ? {1'b0, n1} : 3'd0);
wire [2:0] fd = ((t0 >= T_DP) ? {1'b0, n0} : 3'd0) + ((t1 >= T_DP) ? {1'b0, n1} : 3'd0);

always @(posedge clk_sys) begin
	failcount <= failcount + {29'd0, fa};
	dfail <= dfail + {29'd0, fd};
	if(n0 != 0) begin
		failphase[(t0 < T_DP) ? t0[1:0] : 2'd3] <= 1'b1;
		if(t0 >= T_DP) dflags[(t0 == T_DP) ? 2'd3 : t0[1:0]] <= 1'b1;
	end
	if(n1 != 0) begin
		failphase[(t1 < T_DP) ? t1[1:0] : 2'd3] <= 1'b1;
		if(t1 >= T_DP) dflags[(t1 == T_DP) ? 2'd3 : t1[1:0]] <= 1'b1;
	end

	if(rst_sys) begin
		failcount <= 0;
		dfail <= 0;
		failphase <= 0;
		dflags <= 0;
	end
end

endmodule

/////////////////////////////////////////////////////////////////////////////////
// The expected word of {channel, word address} for a seed: two odd multiplies (27x27, one DSP each), one register.

module tester_snes_hash
(
	input             clk,
	input      [23:0] key,
	input      [31:0] seed,
	output     [15:0] h
);

reg  [26:0] x3 = 0;
wire [26:0] x1 = {3'b000, key} ^ seed[26:0];
wire [53:0] p2 = x1 * 27'h5BD1E99;
wire [53:0] p4 = x3 * 27'h2C9277B;

always @(posedge clk) x3 <= p2[53:27] ^ p2[26:0] ^ {seed[31:27], 22'd0};
assign h = p4[50:35] ^ p4[26:11];

endmodule
