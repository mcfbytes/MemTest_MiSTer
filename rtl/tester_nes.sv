// tester_nes.sv: MemTest's tester on NES_MiSTer's own SDRAM controller (sdram_nes.sv), driven the way NES drives it.
// The phases, the display and how to read a failure: README.md, "DE25-Nano: the NES-controller tester".

module tester_nes
#(
	parameter        ADDR_BITS = 25,      // bytes tested: 2**ADDR_BITS (NES's controller takes 25-bit byte addresses)
	parameter  [2:0] PHASES    = 3'b111,  // bit0 verify after the fill (A), bit1 random traffic (B), bit2 refresh exposure (C)
	parameter  [2:0] C_PATS    = 3'b111,  // phase C's patterns, one per loop in turn: bit0 hammer, bit1 paused, bit2 tight loop
	parameter        IDLE_CLKS = 8590909, // phase C's length in clk: 100 ms at 85.909091 MHz
	parameter        B_LOG2    = 20,      // phase B's write/read-back groups per loop: 2**B_LOG2
	parameter        INIT_CLKS = 4096     // clk from rst_n to the first request (the controller's init takes 217)
)
(
	input         clk,
`ifdef MISTER_DE25
	input         clk_ph, // SDRAM_CLK at its phase (sdram_nes.sv)
`endif
	input         rst_n,

	input  [1:0]  sz,     // unused: NES's controller always addresses the same 32 MB
	input  [1:0]  chip,

	output reg [31:0] passcount = 0,
	output reg [31:0] failcount = 0, // mismatched bytes
	output reg  [3:0] failphase = 0, // sticky: bit0 A, bit1 B, bit2 C after the hammer (no refresh), bit3 C after the others
	output reg  [1:0] phase = 0,     // 0 fill and verify A, 1 random B, 2 idle C, 3 verify C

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

// variants by project macro: MEMTEST_NES_RCD=2 (tRCD 2 clocks), MEMTEST_NES_CL=3; the controller's state counter
// holds RCD+CL up to 4
`ifdef MEMTEST_NES_RCD
localparam [2:0] NES_RCD = `MEMTEST_NES_RCD;
`else
localparam [2:0] NES_RCD = 3'd1;
`endif
`ifdef MEMTEST_NES_CL
localparam [2:0] NES_CL = `MEMTEST_NES_CL;
`else
localparam [2:0] NES_CL = 3'd2;
`endif
generate if(NES_RCD + NES_CL > 4) begin : bad
	MEMTEST_NES_RCD_plus_CL_must_be_at_most_4 stop();
end endgenerate

localparam [24:0] AMASK = (25'd1 << ADDR_BITS) - 1'd1;
localparam [23:0] LAST_WORD = (24'd1 << (ADDR_BITS - 1)) - 1'd1;
localparam [23:0] LAST_GRP  = (24'd1 << B_LOG2) - 1'd1;
localparam        HASH_LAT  = 5;

/////////////////////////////////////////////////////////////////////////////////
// NES's controller. init: NES.sv two-flops !clock_locked into it; here the tester's reset does the same.

reg         sd_init = 1;
reg         refresh = 0;
wire [24:0] l_addr[3];
wire  [7:0] l_din[3], l_dout[3];
wire  [2:0] l_rd, l_wr, l_busy;

always @(posedge clk) sd_init <= ~rst_n;

sdram_nes #(.RASCAS_DELAY(NES_RCD), .CAS_LATENCY(NES_CL)) sdram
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

	.ch0_addr   (l_addr[0]), .ch0_rd(l_rd[0]), .ch0_wr(l_wr[0]), .ch0_din(l_din[0]), .ch0_dout(l_dout[0]), .ch0_busy(l_busy[0]),
	.ch1_addr   (l_addr[1]), .ch1_rd(l_rd[1]), .ch1_wr(l_wr[1]), .ch1_din(l_din[1]), .ch1_dout(l_dout[1]), .ch1_busy(l_busy[1]),
	.ch2_addr   (l_addr[2]), .ch2_rd(l_rd[2]), .ch2_wr(l_wr[2]), .ch2_din(l_din[2]), .ch2_dout(l_dout[2]), .ch2_busy(l_busy[2]),

	.refresh    (refresh),
	.ss_in      (16'd0),
	.ss_load    (1'b0),
	.ss_out     ()
);

/////////////////////////////////////////////////////////////////////////////////
// The loop: phase registers describe the slot about to issue; a slot is one op per channel, all three in flight at once.

localparam [2:0] P_FILL = 3'd0, P_VA = 3'd1, P_B = 3'd2, P_C = 3'd3, P_VC = 3'd4, P_LOOP = 3'd7;

reg         run = 0;
reg  [31:0] wait_cnt = 0;
reg   [2:0] ph = P_FILL;
reg  [23:0] w = 0;        // word in FILL/VA/VC, group in B, slot in C
reg   [2:0] j = 0;        // B: step within a group
reg  [24:0] ba = 0;       // B: the group's address on ch1
reg  [63:0] rng = 64'h9E3779B97F4A7C15;
reg  [31:0] seed = 32'h1234_5678;
reg  [31:0] tclk = 0;     // C: clk since the phase began
reg   [1:0] cpat = 0;     // C: this loop's pattern
reg   [3:0] since = 0;    // clk since the last issue, for the hash pipelines
reg         pass_pend = 0;
reg   [3:0] ref_div = 0;

wire  [2:0] l_idle;
wire        issue = run && (&l_idle) && (since > HASH_LAT);

function [63:0] xs(input [63:0] x);
	reg [63:0] t;
	begin
		t = x ^ (x << 13);
		t = t ^ (t >> 7);
		xs = t ^ (t << 17);
	end
endfunction

function [1:0] next_pat(input [1:0] p);
	begin
		next_pat = p;
		case(p)
			0: next_pat = C_PATS[1] ? 2'd1 : C_PATS[2] ? 2'd2 : 2'd0;
			1: next_pat = C_PATS[2] ? 2'd2 : C_PATS[0] ? 2'd0 : 2'd1;
			default: next_pat = C_PATS[0] ? 2'd0 : C_PATS[1] ? 2'd1 : 2'd2;
		endcase
	end
endfunction

// the slot's ops: valid, write, address, data inverted (B's first write), checked, error tag (failphase bit)
reg         d_v[3], d_we[3], d_inv[3], d_chk[3];
reg  [24:0] d_a[3];
reg   [1:0] d_tag[3];

wire  [1:0] vtag = (ph != P_C && ph != P_VC) ? 2'd0 : (cpat == 0) ? 2'd2 : 2'd3;
wire [24:0] r0 = rng[24:0] & AMASK;
wire [24:0] r2 = rng[49:25] & AMASK;

always_comb begin
	integer i;
	for(i = 0; i < 3; i = i + 1) begin
		d_v[i] = 0; d_we[i] = 0; d_inv[i] = 0; d_chk[i] = 0; d_a[i] = 0; d_tag[i] = 0;
	end

	case(ph)
		// ch0 the word's low byte, ch1 its high byte (two byte-masked writes); ch2 re-reads one word per 16 for refresh
		P_FILL, P_VA, P_VC: begin
			d_v[0] = 1; d_we[0] = (ph == P_FILL); d_chk[0] = (ph != P_FILL); d_a[0] = {w, 1'b0}; d_tag[0] = vtag;
			d_v[1] = 1; d_we[1] = (ph == P_FILL); d_chk[1] = (ph != P_FILL); d_a[1] = {w, 1'b1}; d_tag[1] = vtag;
			d_v[2] = (w[3:1] == 3'b001); d_chk[2] = 1; d_tag[2] = vtag;
			d_a[2] = {w[23:4], 4'd0, ~w[0]};
		end

		// ch1 per group: write ~H, read it, write H, read it, read the word's other byte (a refresh, as NES's same-word read)
		P_B: begin
			d_v[1] = 1; d_tag[1] = 1;
			d_we[1] = (j == 0 || j == 2);
			d_chk[1] = !d_we[1];
			d_inv[1] = (j < 2);
			d_a[1] = (j == 4) ? (ba ^ 25'd1) : ba;

			d_v[0] = 1; d_chk[0] = 1; d_tag[0] = 1;
			d_a[0] = (r0[24:1] == ba[24:1]) ? (r0 ^ 25'd2) : r0;

			d_v[2] = rng[63]; d_chk[2] = 1; d_tag[2] = 1;
			d_a[2] = (r2[24:1] == ba[24:1]) ? (r2 ^ 25'd2) : r2;
		end

		// pattern 0: ch1 alternates two words in two rows (no refresh); 2: reads both bytes of each (one refresh per word)
		P_C: if(cpat != 1) begin
			d_v[1] = 1; d_chk[1] = 1; d_tag[1] = vtag;
			d_a[1] = (cpat == 0) ? {23'd0, w[0], 1'b0} : {23'd0, w[1:0]};
		end

		default: ;
	endcase
end

// the next phase after this one, skipping those PHASES leaves out
reg  [2:0] nph;
always_comb begin
	case(ph)
		P_FILL:  nph = PHASES[0] ? P_VA : PHASES[1] ? P_B : PHASES[2] ? P_C : P_LOOP;
		P_VA:    nph = PHASES[1] ? P_B : PHASES[2] ? P_C : P_LOOP;
		P_B:     nph = PHASES[2] ? P_C : P_LOOP;
		P_C:     nph = P_VC;
		default: nph = P_LOOP;
	endcase
end

wire ph_end = (ph == P_B) ? (j == 4 && w == LAST_GRP) :
              (ph == P_C) ? (tclk >= IDLE_CLKS) :
                            (w == LAST_WORD);

wire [63:0] rng_n = xs(rng);

// After a write, sdram_nes marks a channel's cache empty with word 0xFFFFFF: a read of that word then returns stale
// data. NES never addresses it (README.md), so B's write/read-back target stays off it.
wire [24:0] ba_raw  = rng_n[63:39] & AMASK;
wire [24:0] ba_next = (ba_raw[24:1] == 24'hFFFFFF) ? (ba_raw ^ 25'd2) : ba_raw;

always @(posedge clk) begin
	if(since <= HASH_LAT) since <= since + 1'd1;
	tclk <= tclk + 1'd1;

	// nes.v: refresh = corepause_active_delay && ppu_ce_pause, one clk85/4 cycle in every PPU tick (16 clk85)
	ref_div <= ref_div + 1'd1;
	refresh <= run && (ph == P_C) && (cpat == 1) && (ref_div[3:2] == 0);

	if(pass_pend && (&l_idle)) pass_pend <= 0;

	if(issue) begin
		since <= 0;
		rng   <= rng_n;
		if(ph_end) begin
			w <= 0;
			j <= 0;
			tclk <= 0;
			ba <= ba_next;
			if(nph == P_LOOP) begin
				ph <= P_FILL;
				seed <= seed + 32'h9E3779B9;
				cpat <= next_pat(cpat);
				pass_pend <= 1;
			end
			else ph <= nph;
		end
		else if(ph == P_B) begin
			j <= j + 1'd1;
			if(j == 4) begin
				j  <= 0;
				w  <= w + 1'd1;
				ba <= ba_next;
			end
		end
		else w <= w + 1'd1;
	end

	phase <= (ph == P_FILL || ph == P_VA) ? 2'd0 : (ph == P_B) ? 2'd1 : (ph == P_C) ? 2'd2 : 2'd3;

	if(~rst_n) begin
		run <= 0;
		wait_cnt <= 0;
		ph <= P_FILL;
		w <= 0;
		j <= 0;
		rng <= 64'h9E3779B97F4A7C15;
		seed <= 32'h1234_5678;
		cpat <= C_PATS[0] ? 2'd0 : C_PATS[1] ? 2'd1 : 2'd2;
		pass_pend <= 0;
		refresh <= 0;
	end
	else if(!run) begin
		wait_cnt <= wait_cnt + 1'd1;
		if(wait_cnt >= INIT_CLKS) run <= 1;
	end
end

/////////////////////////////////////////////////////////////////////////////////
// Expected data: a hash of the word address and the loop's seed, so no shadow memory; HASH_LAT clk behind the slot.

wire [7:0] l_hash[3];
wire [2:0] l_err;
wire [1:0] l_etag[3];

genvar g;
generate for(g = 0; g < 3; g = g + 1) begin : ch
	tester_nes_hash hash(.clk(clk), .addr(d_a[g]), .seed(seed), .h(l_hash[g]));

	tester_nes_lane lane
	(
		.clk(clk),
		.rst(~rst_n),
		.start(issue & d_v[g]),
		.op_we(d_we[g]),
		.op_addr(d_a[g]),
		.op_data(l_hash[g] ^ {8{d_inv[g]}}),
		.op_chk(d_chk[g]),
		.op_tag(d_tag[g]),
		.idle(l_idle[g]),
		.rd(l_rd[g]),
		.wr(l_wr[g]),
		.addr(l_addr[g]),
		.din(l_din[g]),
		.busy(l_busy[g]),
		.dout(l_dout[g]),
		.err(l_err[g]),
		.err_tag(l_etag[g])
	);
end endgenerate

always @(posedge clk) begin
	integer i;
	for(i = 0; i < 3; i = i + 1) if(l_err[i]) failphase[l_etag[i]] <= 1'b1;
	failcount <= failcount + l_err[0] + l_err[1] + l_err[2];

	// a loop counts once its last slot is done
	if(pass_pend && (&l_idle)) passcount <= passcount + 1'd1;

	if(~rst_n) begin
		passcount <= 0;
		failcount <= 0;
		failphase <= 0;
	end
end

endmodule

/////////////////////////////////////////////////////////////////////////////////
// One channel as NES drives it: a level request held until the controller is done with it, then one clk low.

module tester_nes_lane
(
	input             clk,
	input             rst,

	input             start,
	input             op_we,
	input      [24:0] op_addr,
	input       [7:0] op_data, // the write data, or the expected read data
	input             op_chk,
	input       [1:0] op_tag,
	output            idle,

	output reg        rd = 0,
	output reg        wr = 0,
	output reg [24:0] addr = 0,
	output reg  [7:0] din = 0,
	input             busy,
	input       [7:0] dout,

	output reg        err = 0,
	output reg  [1:0] err_tag = 0
);

reg [1:0] st = 0;
reg       chk = 0;
reg [7:0] exp = 0;
reg [1:0] tag = 0;

assign idle = (st == 0);

always @(posedge clk) begin
	err <= 0;
	case(st)
		0: if(start) begin
				rd   <= ~op_we;
				wr   <= op_we;
				addr <= op_addr;
				din  <= op_data;
				exp  <= op_data;
				chk  <= op_chk & ~op_we;
				tag  <= op_tag;
				st   <= 1;
			end
		1: if(busy) st <= 2;
		default: if(!busy) begin
				rd      <= 0;
				wr      <= 0;
				err     <= chk && (dout != exp);
				err_tag <= tag;
				st      <= 0;
			end
	endcase

	if(rst) begin
		rd <= 0;
		wr <= 0;
		st <= 0;
	end
end

endmodule

/////////////////////////////////////////////////////////////////////////////////
// The expected byte at addr for a seed: two odd multiplies (27x27, one DSP each) with folds; latency 5 clk.

module tester_nes_hash
(
	input             clk,
	input      [24:0] addr,
	input      [31:0] seed,
	output reg  [7:0] h = 0
);

reg [26:0] x1 = 0, x3 = 0;
reg [53:0] p2 = 0, p4 = 0;
reg  [3:0] b0 = 0;

always @(posedge clk) begin
	x1 <= {3'b000, addr[24:1]} ^ seed[26:0];
	p2 <= x1 * 27'h5BD1E99;
	x3 <= p2[53:27] ^ p2[26:0] ^ {seed[31:27], 22'd0};
	p4 <= x3 * 27'h2C9277B;
	b0 <= {b0[2:0], addr[0]};
	h  <= b0[3] ? (p4[50:43] ^ p4[26:19]) : (p4[42:35] ^ p4[18:11]);
end

endmodule
