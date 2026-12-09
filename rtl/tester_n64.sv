// tester_n64.sv: MemTest's tester on N64_MiSTer's own SDRAM controller (sdram_n64.sv), driven the way N64 drives it.
// The phases, the display and how to read a failure: README.md, "DE25-Nano: the N64-controller tester".

module tester_n64
#(
	parameter        ADDR_BITS = 25,     // 32-bit words tested: 2**ADDR_BITS (25 = both 64 MB chips), at least 12
	parameter        B_LOG2    = 19,     // phase B's groups per loop: 2**B_LOG2
	parameter        INIT_CLKS = 16384,  // clk from rst_n to the first request (the controller's init takes 12100)
	parameter        TMO_LOG2  = 16      // clk without progress before an op counts as hung
)
(
	input         clk,
`ifdef MISTER_DE25
	input         clk_ph, // SDRAM_CLK at its phase (sdram_n64.sv's clk_sdram)
`endif
	input         rst_n,

	input  [1:0]  sz,     // unused: the tester always covers 2**ADDR_BITS words over both chips
	input  [1:0]  chip,

	output reg [31:0] passcount = 0,
	output reg [31:0] failcount = 0, // mismatched bytes, plus one per hung op
	output reg  [3:0] failphase = 0, // sticky: bit0 verify, bit1 ch1 masked write, bit2 ch2 write, bit3 random bursts
	output reg  [3:0] failflags = 0, // sticky: bit3 an op hung, bit1 chip 1 (nCS high) bad, bit0 chip 0 bad
	output reg  [1:0] phase = 0,     // 0 fill and verify, 1 random B, 3 final verify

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

localparam [24:0] AMASK    = (25'd1 << ADDR_BITS) - 1'd1;
localparam [25:0] NWORDS   = 26'd1 << ADDR_BITS;
localparam [24:0] LAST_FW  = (25'd1 << (ADDR_BITS - 1)) - 1'd1;
localparam [23:0] LAST_GRP = (24'd1 << B_LOG2) - 1'd1;
localparam        HASH_LAT = 5;

// Word index to N64 byte address: chip, column bit 9 and banks from the low bits, so a small test covers all.
function automatic [26:0] amap(input [24:0] d);
	amap = {d[11], d[8], d[10:9], d[24:12], d[7:0], 2'b00};
endfunction

/////////////////////////////////////////////////////////////////////////////////
// N64's controller: ch1 the SDRamMux port (reads, byte-masked writes), ch2 the GB ROM download (writes), ch3 tied off.

reg         sd_init = 1;
wire [26:0] c1_addr, c2_addr;
wire [31:0] c1_din, c1_dout, c2_din;
wire  [3:0] c1_be;
wire        c1_req, c1_rnw, c1_ready, c1_rqp, c2_req, c2_ready;

always @(posedge clk) sd_init <= ~rst_n;

sdram_n64 sdram
(
	.init            (sd_init),
	.clk             (clk),
`ifdef MISTER_DE25
	.clk_sdram       (clk_ph),
	.SDRAM_CLK       (DRAM_CLK),
`endif
	.SDRAM_DQ        (DRAM_DQ),
	.SDRAM_A         (DRAM_ADDR),
	.SDRAM_DQML      (DRAM_LDQM),
	.SDRAM_DQMH      (DRAM_UDQM),
	.SDRAM_BA        ({DRAM_BA_1, DRAM_BA_0}),
	.SDRAM_nCS       (DRAM_CS_N),
	.SDRAM_nWE       (DRAM_WE_N),
	.SDRAM_nRAS      (DRAM_RAS_N),
	.SDRAM_nCAS      (DRAM_CAS_N),
	.SDRAM_CKE       (),

	.ch1_addr        (c1_addr),
	.ch1_dout        (c1_dout),
	.ch1_din         (c1_din),
	.ch1_req         (c1_req),
	.ch1_rnw         (c1_rnw),
	.ch1_be          (c1_be),
	.ch1_ready       (c1_ready),
	.ch1_reqprocessed(c1_rqp),

	.ch2_addr        (c2_addr),
	.ch2_dout        (),
	.ch2_din         (c2_din),
	.ch2_req         (c2_req),
	.ch2_rnw         (1'b0),
	.ch2_ready       (c2_ready),

	.ch3_addr        (27'd0),
	.ch3_dout        (),
	.ch3_din         (16'd0),
	.ch3_req         (1'b0),
	.ch3_rnw         (1'b1),
	.ch3_ready       ()
);

/////////////////////////////////////////////////////////////////////////////////
// The loop. A slot is one op per channel, both in flight at once; ph/w/j describe the slot about to issue.

localparam [2:0] P_FILL = 3'd0, P_VA = 3'd1, P_B = 3'd2, P_VB = 3'd3, P_LOOP = 3'd7;

reg         run = 0;
reg  [31:0] wait_cnt = 0;
reg   [2:0] ph = P_FILL;
reg  [25:0] w = 0;        // FILL: word pair; VA/VB: next word
reg  [23:0] g = 0;        // B: group
reg   [2:0] j = 0;        // B: step in the group
reg  [24:0] a1 = 0, a2 = 0;
reg   [3:0] be1 = 4'hF;
reg  [63:0] rng = 64'h9E3779B97F4A7C15;
reg  [31:0] seed = 32'h1234_5678;
reg   [3:0] since = 0;
reg         pass_pend = 0;

wire        l1_idle, l2_idle;
wire        issue = run && l1_idle && l2_idle && (since > HASH_LAT) && !pass_pend;

function [63:0] xs(input [63:0] x);
	reg [63:0] t;
	begin
		t = x ^ (x << 13);
		t = t ^ (t >> 7);
		xs = t ^ (t << 17);
	end
endfunction

function [31:0] bytemask(input [3:0] be);
	bytemask = {{8{be[3]}}, {8{be[2]}}, {8{be[1]}}, {8{be[0]}}};
endfunction

wire [24:0] r1 = rng[24:0] & AMASK;
wire [24:0] r2 = rng[49:25] & AMASK;
wire [25:0] vrem = NWORDS - w;
wire  [8:0] vlen = ({1'b0, rng[57:50]} + 1'd1 > vrem) ? vrem[8:0] : {1'b0, rng[57:50]} + 1'd1;

// the slot's ops. ch1: valid, write, word, burst length, write data xor, byte enables, read data xor, checked, tag
reg         o1_v, o1_we, o1_chk, o2_v, o2_inv;
reg  [24:0] o1_d, o2_d;
reg   [8:0] o1_n;
reg  [31:0] o1_x, o1_rx;
reg   [3:0] o1_be;
reg   [1:0] o1_tag;

always_comb begin
	o1_v = 0; o1_we = 0; o1_chk = 0; o1_d = 0; o1_n = 9'd1; o1_x = 0; o1_rx = 0; o1_be = 4'hF; o1_tag = 0;
	o2_v = 0; o2_inv = 0; o2_d = 0;

	case(ph)
		// ch1 writes the pair's even word, ch2 its odd word
		P_FILL: begin
			o1_v = 1; o1_we = 1; o1_d = {w[23:0], 1'b0};
			o2_v = 1; o2_d = {w[23:0], 1'b1};
		end

		// ch1 reads a burst as SDRamMux does; ch2 rewrites a random word with its own value
		P_VA, P_VB: begin
			o1_v = 1; o1_chk = 1; o1_d = w[24:0]; o1_n = vlen; o1_tag = 0;
			o2_v = 1; o2_d = r2;
		end

		// a1 written inverted under be1 by ch1, a2 inverted by ch2; both read back, restored, read again
		P_B: case(j)
			0: begin
				o1_v = 1; o1_we = 1; o1_d = a1; o1_x = 32'hFFFFFFFF; o1_be = be1;
				o2_v = 1; o2_d = a2; o2_inv = 1;
			end
			1: begin o1_v = 1; o1_chk = 1; o1_d = a1; o1_rx = bytemask(be1); o1_tag = 1; end
			2: begin o1_v = 1; o1_chk = 1; o1_d = a2; o1_rx = 32'hFFFFFFFF;  o1_tag = 2; end
			3: begin
				o1_v = 1; o1_we = 1; o1_d = a1;
				o2_v = 1; o2_d = a2;
			end
			4: begin o1_v = 1; o1_chk = 1; o1_d = a1; o1_n = 9'd2; o1_tag = 1; end
			5: begin
				o1_v = 1; o1_chk = 1; o1_d = a2; o1_tag = 2;
				o2_v = 1; o2_d = r2;
			end
			default: begin
				o1_v = 1; o1_chk = 1; o1_d = r1; o1_n = {3'd0, rng[55:50]} + 1'd1; o1_tag = 3;
				o2_v = 1; o2_d = r2;
			end
		endcase

		default: ;
	endcase
end

reg  [2:0] nph;
always_comb begin
	case(ph)
		P_FILL:  nph = P_VA;
		P_VA:    nph = P_B;
		P_B:     nph = P_VB;
		default: nph = P_LOOP;
	endcase
end

wire ph_end = (ph == P_FILL) ? (w[24:0] == LAST_FW) :
              (ph == P_B)    ? (j == 3'd6 && g == LAST_GRP) :
                               (w + vlen == NWORDS);

wire [63:0] rng_n = xs(rng);
wire [24:0] a1_n  = rng_n[24:0] & AMASK;
wire [24:0] a2_r  = rng_n[49:25] & AMASK;
wire [24:0] a2_n  = (a2_r == a1_n) ? (a2_r ^ 25'd1) : a2_r;
wire  [3:0] be1_n = (rng_n[63:60] == 4'd0) ? 4'hF : rng_n[63:60];

always @(posedge clk) begin
	if(since <= HASH_LAT) since <= since + 1'd1;
	// the seed changes only between loops, with both lanes idle; the write hashes then settle again
	if(pass_pend && l1_idle && l2_idle) begin
		pass_pend <= 0;
		seed      <= seed + 32'h9E3779B9;
		since     <= 0;
	end

	if(issue) begin
		since <= 0;
		rng   <= rng_n;
		if(ph_end) begin
			w  <= 0;
			g  <= 0;
			j  <= 0;
			a1 <= a1_n; a2 <= a2_n; be1 <= be1_n;
			if(nph == P_LOOP) begin
				ph <= P_FILL;
				pass_pend <= 1;
			end
			else ph <= nph;
		end
		else if(ph == P_B) begin
			j <= j + 1'd1;
			if(j == 3'd6) begin
				j  <= 0;
				g  <= g + 1'd1;
				a1 <= a1_n; a2 <= a2_n; be1 <= be1_n;
			end
		end
		else if(ph == P_FILL) w <= w + 1'd1;
		else w <= w + vlen;
	end

	phase <= (ph == P_FILL || ph == P_VA) ? 2'd0 : (ph == P_B) ? 2'd1 : 2'd3;

	if(~rst_n) begin
		run <= 0;
		wait_cnt <= 0;
		ph <= P_FILL;
		w <= 0;
		g <= 0;
		j <= 0;
		rng <= 64'h9E3779B97F4A7C15;
		seed <= 32'h1234_5678;
		pass_pend <= 0;
	end
	else if(!run) begin
		wait_cnt <= wait_cnt + 1'd1;
		if(wait_cnt >= INIT_CLKS) run <= 1;
	end
end

/////////////////////////////////////////////////////////////////////////////////
// Expected data: a hash of the word index and the loop's seed, so no shadow memory.

wire [31:0] h1, h2, hc;
wire [24:0] chk_d;

tester_n64_hash hash1(.clk(clk), .d(o1_d),  .seed(seed), .h(h1));
tester_n64_hash hash2(.clk(clk), .d(o2_d),  .seed(seed), .h(h2));
tester_n64_hash hashc(.clk(clk), .d(chk_d), .seed(seed), .h(hc));

wire [2:0] e1_bytes;
wire [1:0] e1_tag;
wire       e1_chip, hang1, hang2;

tester_n64_ch1 #(.ADDR_BITS(ADDR_BITS), .TMO_LOG2(TMO_LOG2)) lane1
(
	.clk(clk), .rst(~rst_n),
	.start(issue & o1_v), .op_we(o1_we), .op_d(o1_d), .op_n(o1_n), .op_data(h1 ^ o1_x), .op_be(o1_be),
	.op_rx(o1_rx), .op_chk(o1_chk), .op_tag(o1_tag), .idle(l1_idle),
	.req(c1_req), .rnw(c1_rnw), .addr(c1_addr), .din(c1_din), .be(c1_be),
	.ready(c1_ready), .reqprocessed(c1_rqp), .dout(c1_dout),
	.chk_d(chk_d), .chk_h(hc), .err_bytes(e1_bytes), .err_tag(e1_tag), .err_chip(e1_chip), .hang(hang1)
);

tester_n64_ch2 #(.TMO_LOG2(TMO_LOG2)) lane2
(
	.clk(clk), .rst(~rst_n),
	.start(issue & o2_v), .op_addr(amap(o2_d)), .op_data(h2 ^ {32{o2_inv}}), .idle(l2_idle),
	.req(c2_req), .addr(c2_addr), .din(c2_din), .ready(c2_ready), .hang(hang2)
);

always @(posedge clk) begin
	if(e1_bytes != 0) begin
		failphase[e1_tag] <= 1'b1;
		failflags[e1_chip] <= 1'b1;
	end
	if(hang1 | hang2) failflags[3] <= 1'b1;
	failcount <= failcount + e1_bytes + hang1 + hang2;

	// a loop counts once its last slot is done
	if(pass_pend && l1_idle && l2_idle) passcount <= passcount + 1'd1;

	if(~rst_n) begin
		passcount <= 0;
		failcount <= 0;
		failphase <= 0;
		failflags <= 0;
	end
end

endmodule

/////////////////////////////////////////////////////////////////////////////////
// Channel 1 as SDRamMux drives it: a one-clk ch1_req, the next burst word's request on ch1_reqprocessed.

module tester_n64_ch1
#(
	parameter ADDR_BITS = 25,
	parameter TMO_LOG2  = 16
)
(
	input             clk,
	input             rst,

	input             start,
	input             op_we,
	input      [24:0] op_d,
	input       [8:0] op_n,
	input      [31:0] op_data,
	input       [3:0] op_be,
	input      [31:0] op_rx,   // xor on the expected read data
	input             op_chk,
	input       [1:0] op_tag,
	output            idle,

	output reg        req = 0,
	output reg        rnw = 1,
	output reg [26:0] addr = 0,
	output reg [31:0] din = 0,
	output reg  [3:0] be = 4'hF,
	input             ready,
	input             reqprocessed,
	input      [31:0] dout,

	output     [24:0] chk_d,   // to the check hash, in the clk of ready
	input      [31:0] chk_h,   // its hash, HASH_LAT clk later
	output reg  [2:0] err_bytes = 0,
	output reg  [1:0] err_tag = 0,
	output reg        err_chip = 0,
	output reg        hang = 0
);

localparam [24:0] AMASK = (25'd1 << ADDR_BITS) - 1'd1;

// Word index to N64 byte address: chip, column bit 9 and banks from the low bits, so a small test covers all.
function automatic [26:0] amap(input [24:0] d);
	amap = {d[11], d[8], d[10:9], d[24:12], d[7:0], 2'b00};
endfunction

reg                st = 0;
reg         [24:0] id = 0, rd = 0;   // next word to request, next word to return
reg          [8:0] left_i = 0, left_r = 0;
reg         [31:0] rx = 0;
reg                chk = 0;
reg          [1:0] tag = 0;
reg [TMO_LOG2-1:0] tmo = 0;

// the check pipeline: HASH_LAT (5) stages beside the hash
reg  [4:0] p_v = 0;
reg [31:0] p_dat[5], p_rx[5];
reg  [1:0] p_tag[5];
reg  [4:0] p_chip = 0;

assign idle  = ~st;
assign chk_d = rd;

wire [31:0] diff = p_dat[4] ^ p_rx[4] ^ chk_h;

always @(posedge clk) begin
	integer i;
	req  <= 0;
	hang <= 0;

	p_v    <= {p_v[3:0], st & ready & chk};
	p_chip <= {p_chip[3:0], rd[11]};
	p_dat[0] <= dout; p_rx[0] <= rx; p_tag[0] <= tag;
	for(i = 1; i < 5; i = i + 1) begin p_dat[i] <= p_dat[i-1]; p_rx[i] <= p_rx[i-1]; p_tag[i] <= p_tag[i-1]; end

	err_bytes <= p_v[4] ? (|diff[31:24]) + (|diff[23:16]) + (|diff[15:8]) + (|diff[7:0]) : 3'd0;
	err_tag   <= p_tag[4];
	err_chip  <= p_chip[4];

	if(!st) begin
		if(start) begin
			st     <= 1;
			req    <= 1;
			rnw    <= ~op_we;
			addr   <= amap(op_d);
			din    <= op_data;
			be     <= op_we ? op_be : 4'hF;
			id     <= (op_d + 1'd1) & AMASK;
			rd     <= op_d;
			left_i <= op_n - 1'd1;
			left_r <= op_n;
			rx     <= op_rx;
			chk    <= op_chk & ~op_we;
			tag    <= op_tag;
			tmo    <= 0;
		end
	end
	else begin
		tmo <= tmo + 1'd1;
		if(rnw && reqprocessed && left_i != 0) begin
			req    <= 1;
			addr   <= amap(id);
			id     <= (id + 1'd1) & AMASK;
			left_i <= left_i - 1'd1;
			tmo    <= 0;
		end
		if(ready) begin
			tmo <= 0;
			if(!rnw) st <= 0;
			else begin
				rd     <= (rd + 1'd1) & AMASK;
				left_r <= left_r - 1'd1;
				if(left_r == 9'd1) st <= 0;
			end
		end
		if(&tmo) begin
			hang <= 1;
			st   <= 0;
		end
	end

	if(rst) begin
		req <= 0;
		st  <= 0;
		p_v <= 0;
	end
end

endmodule

/////////////////////////////////////////////////////////////////////////////////
// Channel 2 as N64's GB ROM download drives it: a one-clk ch2_req, address and data held until ch2_ready.

module tester_n64_ch2
#(
	parameter TMO_LOG2 = 16
)
(
	input             clk,
	input             rst,

	input             start,
	input      [26:0] op_addr,
	input      [31:0] op_data,
	output            idle,

	output reg        req = 0,
	output reg [26:0] addr = 0,
	output reg [31:0] din = 0,
	input             ready,
	output reg        hang = 0
);

reg                st = 0;
reg [TMO_LOG2-1:0] tmo = 0;

assign idle = ~st;

always @(posedge clk) begin
	req  <= 0;
	hang <= 0;
	if(!st) begin
		if(start) begin
			st   <= 1;
			req  <= 1;
			addr <= op_addr;
			din  <= op_data;
			tmo  <= 0;
		end
	end
	else begin
		tmo <= tmo + 1'd1;
		if(ready) st <= 0;
		if(&tmo) begin
			hang <= 1;
			st   <= 0;
		end
	end

	if(rst) begin
		req <= 0;
		st  <= 0;
	end
end

endmodule

/////////////////////////////////////////////////////////////////////////////////
// The expected word at index d for a seed, both sampled together: two odd multiplies with folds; latency 5 clk.

module tester_n64_hash
(
	input             clk,
	input      [24:0] d,
	input      [31:0] seed,
	output reg [31:0] h = 0
);

reg [26:0] x1 = 0, x3 = 0;
reg [53:0] p2 = 0, p4 = 0;
reg  [4:0] s1 = 0, s2 = 0;

always @(posedge clk) begin
	x1 <= {2'b00, d} ^ seed[26:0];
	s1 <= seed[31:27];
	p2 <= x1 * 27'h5BD1E99;
	s2 <= s1;
	x3 <= p2[53:27] ^ p2[26:0] ^ {s2, 22'd0};
	p4 <= x3 * 27'h2C9277B;
	h  <= p4[50:19] ^ {p4[18:0], 13'd0};
end

endmodule
