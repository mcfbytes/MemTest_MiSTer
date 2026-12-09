// SPDX-License-Identifier: GPL-3.0-or-later
// ddrlat bench (tb/ddrlat.sh): rtl/ddrlat.sv against two DDRAM-shaped models of known read latency L (the first
// word sampled L edges after the accept, the rest back to back) and write cost W (BUSY high W-1 cycles after each
// accepted write). Every record is checked against the value the model implies; a model that corrupts every CP-th
// word it returns must give exactly that many data errors. Then one frame of each display mode to a PPM.
`timescale 1ns/1ps
`default_nettype none

module ddr_model #(parameter RW = 10)
(
	input  wire        clk,
	input  wire [31:0] L,
	input  wire [31:0] W,
	input  wire [31:0] CP,        // corrupt every CP-th returned word; 0 never
	input  wire [31:0] HP,        // a hold of HL cycles every HP cycles (the scaler's turn); 0 never
	input  wire [31:0] HL,
	output wire        busy,
	input  wire  [7:0] bc,
	input  wire [28:0] addr,
	output wire [63:0] dout,
	output wire        dv,
	input  wire        rd,
	input  wire [63:0] din,
	input  wire  [7:0] be,
	input  wire        we,
	output integer     n_corrupt,
	output integer     n_wr,
	output integer     n_rdcmd,
	output integer     bad_bc
);
reg [63:0] mem[0:8*(1<<RW)-1];
integer wb = 0, hc = 0, act = 0, qw = 0, qb = 0, ql = 0, wbeat = 0, nret = 0, ql_w = 1;
reg [28:0] qa;
reg [28:0] wa;
integer i;
initial begin
	for (i = 0; i < 8*(1<<RW); i = i + 1) mem[i] = 64'hDEAD_0000_0000_BEEF ^ i;
	n_corrupt = 0; n_wr = 0; n_rdcmd = 0; bad_bc = 0;
end
function integer idx(input [28:0] a);
	reg [28:0] o;
	begin
		o = a - 29'h0600_0000;
		if (a < 29'h0600_0000 || o[28:20] > 7 || o[19:0] >= (1 << RW)) idx = -1;
		else idx = o[22:20] * (1 << RW) + o[19:0];
	end
endfunction
wire hold = (HP != 0) && ((hc % HP) < HL);
assign busy = (wb != 0) || hold;
assign dv   = (act != 0) && (qw == 0);
wire [63:0] word = (idx(qa + qb) >= 0) ? mem[idx(qa + qb)] : 64'd0;
assign dout = ((CP != 0) && ((nret + 1) % CP == 0)) ? (word ^ 64'h1) : word;
integer k, j;
always @(posedge clk) begin
	hc <= hc + 1;
	if (wb != 0) wb <= wb - 1;
	if (act != 0) begin
		if (qw != 0) qw <= qw - 1;
		else begin
			nret <= nret + 1;
			if ((CP != 0) && ((nret + 1) % CP == 0)) n_corrupt <= n_corrupt + 1;
			if (qb == ql - 1) act <= 0; else qb <= qb + 1;
		end
	end
	if (!busy && rd) begin
		if (act != 0) $display("MODEL ERROR: a read while a read is open");
		act <= 1; qa <= addr; qb <= 0; ql <= bc; qw <= L - 1; n_rdcmd <= n_rdcmd + 1;
		if (bc == 0) bad_bc <= bad_bc + 1;
	end
	if (!busy && we) begin
		k = (wbeat == 0) ? idx(addr) : idx(wa + wbeat);
		if (wbeat == 0) wa <= addr;
		if (k >= 0) for (j = 0; j < 8; j = j + 1) if (be[j]) mem[k][8*j +: 8] <= din[8*j +: 8];
		n_wr <= n_wr + 1;
		if (wbeat + 1 >= ((wbeat == 0) ? bc : ql_w)) wbeat <= 0; else wbeat <= wbeat + 1;
		if (wbeat == 0) ql_w <= bc;
		wb <= W - 1;
	end
end
endmodule

module ddrlat_tb;
localparam RW = 10, N1B = 5, N2B = 10, N3B = 4, N4B = 4, SETB = 6;
reg clk = 0, rclk = 0, rst = 1, start = 0, port = 1;
always #4 clk = ~clk;
always #18.5 rclk = ~rclk;

reg  [31:0] aL = 8, aW = 2, aCP = 0, aHP = 0, aHL = 0, bL = 8, bW = 2, bCP = 0, bHP = 0, bHL = 0;
reg  [11:0] in_w = 640, in_h = 480;
wire        busy, fb_en;
reg  [10:0] raddr = 0;
reg         vid_on = 0;
wire [10:0] vraddr;
wire [31:0] rdata;
wire        a_busy, a_dv, a_rd, a_we, b_busy, b_dv, b_rd, b_we;
wire  [7:0] a_bc, a_be, b_bc, b_be;
wire [28:0] a_addr, b_addr;
wire [63:0] a_dout, a_din, b_dout, b_din;
integer     a_cor, a_nwr, a_nrd, a_bbc, b_cor, b_nwr, b_nrd, b_bbc;

ddrlat #(.HAS_B(1), .RW(RW), .N1B(N1B), .N2B(N2B), .N3B(N3B), .N4B(N4B), .SETB(SETB), .TMOB(18)) dut
(
	.clk(clk), .rst(rst), .start(start), .port(port), .in_w(in_w), .in_h(in_h), .busy(busy), .fb_en(fb_en),
	.rclk(rclk), .raddr(vid_on ? vraddr : raddr), .rdata(rdata),
	.a_busy(a_busy), .a_bc(a_bc), .a_addr(a_addr), .a_dout(a_dout), .a_dv(a_dv), .a_rd(a_rd), .a_din(a_din),
	.a_be(a_be), .a_we(a_we),
	.b_busy(b_busy), .b_bc(b_bc), .b_addr(b_addr), .b_dout(b_dout), .b_dv(b_dv), .b_rd(b_rd), .b_din(b_din),
	.b_be(b_be), .b_we(b_we)
);
ddr_model #(.RW(RW)) ma(.clk(clk), .L(aL), .W(aW), .CP(aCP), .HP(aHP), .HL(aHL), .busy(a_busy), .bc(a_bc),
	.addr(a_addr), .dout(a_dout), .dv(a_dv), .rd(a_rd), .din(a_din), .be(a_be), .we(a_we), .n_corrupt(a_cor),
	.n_wr(a_nwr), .n_rdcmd(a_nrd), .bad_bc(a_bbc));
ddr_model #(.RW(RW)) mb(.clk(clk), .L(bL), .W(bW), .CP(bCP), .HP(bHP), .HL(bHL), .busy(b_busy), .bc(b_bc),
	.addr(b_addr), .dout(b_dout), .dv(b_dv), .rd(b_rd), .din(b_din), .be(b_be), .we(b_we), .n_corrupt(b_cor),
	.n_wr(b_nwr), .n_rdcmd(b_nrd), .bad_bc(b_bbc));

// the posted FIFO's drain must only ever write one beat
always @(posedge clk) if (a_we && !a_busy && dut.f_avail && a_bc != 8'd1) $display("FAIL: drain burst count %0d", a_bc);

integer fails = 0, checks = 0;
reg [31:0] res[0:1023];

task rd_bank(input integer bank);
	integer q;
	begin
		for (q = 0; q < 1024; q = q + 1) begin
			@(negedge rclk) raddr = {bank[0], q[9:0]};
			@(negedge rclk);
			@(negedge rclk) res[q] = rdata;
		end
	end
endtask

task chk(input [255:0] what, input integer a, input [31:0] exp);
	begin
		checks = checks + 1;
		if (res[a] !== exp) begin
			fails = fails + 1;
			if (fails < 60) $display("FAIL %0s: word 0x%03h = %0d (0x%08h), expected %0d (0x%08h)", what, a, res[a], res[a], exp, exp);
		end
	end
endtask

function integer mx(input integer x, input integer y); mx = (x > y) ? x : y; endfunction

task run(input integer p);
	begin
		@(negedge clk) port = p; start = 1;
		@(negedge clk) start = 0;
		wait (busy);
		wait (!busy);
		repeat (20) @(negedge clk);
	end
endtask

// every record against the models' L and W; errors against the corruptions counted
task check_all(input integer p, input integer L, input integer W, input integer ncor, input integer hold);
	integer li, len, n, m1, m2, rnd, b, bin;
	reg [31:0] e;
	begin
		rd_bank(p);
		chk("magic", 0, 32'hDD1A_0001);
		chk("port", 1, p);
		chk("state", 2, {res[2][31:16], 4'h0, 4'hF, 8'h00});
		chk("in_w", 4, in_w);
		chk("in_h", 5, in_h);
		chk("errors", 6, ncor);
		m2 = mx(2, W); m1 = mx(1, W - 1);
		for (li = 0; li < 8; li = li + 1) begin
			len = (li == 0) ? 1 : (li == 1) ? 2 : (li == 2) ? 4 : (li == 3) ? 16 : (li == 4) ? 32 : (li == 5) ? 96 : (li == 6) ? 176 : 255;
			n = 1 << N1B;
			b = 'h080 + 16 * li;
			chk("P1 id", b + 0, {4'h0, 4'd1, 13'd0, li[2:0], 8'd0});
			chk("P1 n", b + 1, n);
			if (ncor == 0) chk("P1 err", b + 2, 0);
			chk("P1 min first", b + 3, L);
			chk("P1 max first", b + 4, L);
			chk("P1 sum first", b + 5, n * L);
			chk("P1 sum first hi", b + 6, 0);
			chk("P1 min last", b + 7, L + len - 1);
			chk("P1 max last", b + 8, L + len - 1);
			chk("P1 sum last", b + 9, n * (L + len - 1));
			if (li < 3) begin
				bin = (L + len - 1 > 126) ? 127 : L + len - 1;
				for (rnd = 0; rnd < 128; rnd = rnd + 1) chk("P1 histogram", 'h100 + 128 * li + rnd, (rnd == bin) ? n : 0);
			end
		end
		n = 1 << N2B;
		for (rnd = 0; rnd < 2; rnd = rnd + 1) begin
			b = 'h010 + 16 * rnd;
			chk("P2 n", b + 1, n);
			if (ncor == 0) chk("P2 err", b + 2, 0);
			chk("P2 busy cycles", b + 11, (n - 1) * (m2 - 2));
			chk("P2 cycles", b + 12, 2 + (n - 1) * m2);
			chk("P2 cycles hi", b + 13, 0);
		end
		n = 1 << N3B;
		chk("P3 n", 'h031, n);
		if (ncor == 0) chk("P3 err", 'h032, 0);
		chk("P3 min first", 'h033, L); chk("P3 max first", 'h034, L); chk("P3 sum first", 'h035, n * L);
		chk("P3 min last", 'h037, L + 3); chk("P3 max last", 'h038, L + 3); chk("P3 sum last", 'h039, n * (L + 3));
		n = 1 << N4B;
		e = 6 * L + 154 + 60 * m2 + 4 * m1;
		for (rnd = 0; rnd < 2; rnd = rnd + 1) begin
			b = rnd ? 'h050 : 'h040;
			chk("P4 rounds", b + 1, n);
			if (ncor == 0) chk("P4 err", b + 2, 0);
			chk("P4 min round", b + 3, e); chk("P4 max round", b + 4, e); chk("P4 sum round", b + 5, n * e);
			chk("P4 RD4 min", b + 7, L + 3); chk("P4 RD4 max", b + 8, L + 3); chk("P4 RD4 sum", b + 9, 4 * n * (L + 3));
		end
		for (rnd = 1; rnd < 3; rnd = rnd + 1) begin
			b = 'h050 + 16 * rnd;
			chk("P5 rounds", b + 1, n);
			if (ncor == 0) chk("P5 err", b + 2, 0);
			checks = checks + 1;
			if (res[b + 11] == 0 || ((rnd == 1 || p == 1) && res[b + 3] < e) || res[b + 4] < res[b + 3]) begin
				fails = fails + 1;
				$display("FAIL P5 way %0d: stream writes %0d, round min %0d max %0d (P4 %0d)", rnd, res[b + 11], res[b + 3], res[b + 4], e);
			end
			if (!hold && W < 13) chk("P5 lost", b + 12, 0);
			if (rnd == 1) chk("P5 way 1 FIFO fill", b + 14, 0);
		end
	end
endtask

integer cfg, Ls[0:5], Ws[0:5], li2, wi, p, t0, corr;
integer fd, x, y, fr;
task frame(input integer mode, input [255:0] name);
	begin
		wait (vid.vc == 1); wait (vid.vc == 0); wait (vid.hc == 0);
		fd = $fopen(name, "w");
		if (mode) $fwrite(fd, "P3\n320 240\n255\n"); else $fwrite(fd, "P3\n640 480\n255\n");
		fr = 0;
		while (fr < ((mode != 0) ? 320 * 240 : 640 * 480)) begin
			@(posedge rclk);
			if (vde && vce) begin $fwrite(fd, "%0d %0d %0d\n", vr, vg, vb); fr = fr + 1; end
		end
		$fclose(fd);
	end
endtask

reg vmode = 0;
reg [2:0] vpage = 0;
reg vbank = 1;
wire vce, vhs, vvs, vde;
wire [7:0] vr, vg, vb;
ddrlat_vid vid(.clk(rclk), .mode(vmode), .page(vpage), .bank(vbank), .raddr(vraddr), .rdata(rdata), .ce(vce),
	.hs(vhs), .vs(vvs), .de(vde), .r(vr), .g(vg), .b(vb));

initial begin
	Ls[0] = 4; Ls[1] = 5; Ls[2] = 13; Ls[3] = 32; Ls[4] = 64; Ls[5] = 130;
	Ws[0] = 1; Ws[1] = 2; Ws[2] = 3; Ws[3] = 9; Ws[4] = 32; Ws[5] = 17;
	repeat (10) @(negedge clk);
	rst = 0;
	wait (dut.st == 4'd1);
	// L 4-64 by W 1-32, each port (A's results through B's model the other way round)
	for (li2 = 0; li2 < 5; li2 = li2 + 1) for (wi = 0; wi < 5; wi = wi + 1) for (p = 0; p < 2; p = p + 1)
	if ((li2 + wi + p) % 2 == 0 || li2 == wi) begin
		aL = Ls[li2]; aW = Ws[wi]; bL = Ls[li2]; bW = Ws[wi];
		in_w = p ? 640 : 320; in_h = p ? 480 : 240;
		run(p);
		t0 = fails;
		check_all(p, Ls[li2], Ws[wi], 0, 0);
		$display("%0s port %0s L %0d W %0d", (fails == t0) ? "PASS" : "FAIL", p ? "B" : "A", Ls[li2], Ws[wi]);
	end
	// the histogram's last bin, from L 130
	aL = 130; aW = 2; bL = 130; bW = 2; run(1); t0 = fails; check_all(1, 130, 2, 0, 0);
	$display("%0s port B L 130 W 2 (bin 127)", (fails == t0) ? "PASS" : "FAIL");
	// corruption: every 97th word returned
	for (p = 0; p < 2; p = p + 1) begin
		aL = 9; aW = 4; bL = 9; bW = 4;
		if (p) begin bCP = 97; corr = b_cor; end else begin aCP = 97; corr = a_cor; end
		run(p); t0 = fails;
		corr = (p ? b_cor : a_cor) - corr;
		check_all(p, 9, 4, corr, 0);
		$display("%0s port %0s corruption: %0d words corrupted, %0d counted", (fails == t0) ? "PASS" : "FAIL",
			p ? "B" : "A", corr, res[6]);
		aCP = 0; bCP = 0;
	end
	// P5 under a held port A (the scaler's turn): the posted FIFO (way 2) must shorten way 1's longest round and queue
	aL = 20; aW = 6; aHP = 4000; aHL = 2500; bL = 20; bW = 2;
	run(1); t0 = fails; check_all(1, 20, 2, 0, 1);
	$display("P5, B with A held 2500 of 4000 cycles: way0 %0d/%0d  way1 %0d/%0d lost %0d maxq %0d  way2 %0d/%0d lost %0d fifo %0d full %0d",
		res['h053], res['h054], res['h063], res['h064], res['h06C], res['h06D], res['h073], res['h074], res['h07C],
		res['h07E], res['h07F]);
	checks = checks + 1;
	if (!(res['h064] > res['h074] && res['h06D] > res['h07D] && res['h07E] > 0)) begin
		fails = fails + 1; $display("FAIL: way 1's longest round or queue not above way 2's, or the FIFO unused");
	end
	$display("%0s P5 held", (fails == t0) ? "PASS" : "FAIL");
	aHP = 0; aHL = 0;
	if (a_bbc + b_bbc != 0) begin fails = fails + 1; $display("FAIL: a burst count of 0"); end
	// the display: page 0 and page 1 of bank B, both modes
	aL = 8; aW = 2; bL = 8; bW = 2; run(1);
	vid_on = 1;
	vmode = 1; vpage = 0; frame(1, "build/ddrlat_tb/page0_320.ppm");
	vmode = 0; vpage = 1; frame(0, "build/ddrlat_tb/page1_640.ppm");
	$display("ddrlat_tb: %0d checks, %0d failed: %0s", checks, fails, fails ? "FAIL" : "PASS");
	$finish;
end
endmodule

`default_nettype wire
