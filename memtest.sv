//============================================================================
//
//  Memory testes for MiSTer.
//  Copyright (C) 2017-2019 Sorgelig
//
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//============================================================================

module emu
(
	`include "sys/emu_ports.vh"
);

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
`ifndef MEMTEST_DDRLAT
assign {DDRAM_CLK, DDRAM_BURSTCNT, DDRAM_ADDR, DDRAM_DIN, DDRAM_BE, DDRAM_RD, DDRAM_WE} = 0;
`endif

assign VGA_SL = 0;
assign VGA_F1 = 0;
assign VGA_SCALER = 0;
assign VIDEO_ARX = 0;
assign VIDEO_ARY = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

assign AUDIO_S = 0;
assign AUDIO_L = 0;
assign AUDIO_R = 0;
assign AUDIO_MIX = 0;

assign LED_DISK  = 0;
assign LED_POWER = 0;
`ifndef MEMTEST_DDRLAT
assign LED_USER  = 0;
`endif
assign BUTTONS   = 0;

wire [31:0] status;
wire  [1:0] buttons;

`include "build_id.v" 
`ifdef MEMTEST_DDRLAT
// the ddrlat bench (DDRLAT.md): Run starts every phase on the port shown
localparam CONF_STR = 
{
	"DDRLAT;", `SYS_LW_CAPS ";",
`ifdef MISTER_DE25_DDRAM2
	"O1,Port,DDRAM2,DDRAM;",
`endif
	"O2,Input size,640x480,320x240;",
	"O3,Page cycle,Off,4 s;",
	"T4,Run;",
	"J1,Run,Port,Input size;",
	"jn,A,B,X;",
	"V,v",`BUILD_DATE
};
`elsif MISTER_DE25
// fixed clock on the DE25: both of the first two buttons reset the test
localparam CONF_STR = 
{
	"MEMTEST;", `SYS_LW_CAPS ";",
	"J1, Reset Test, Reset Test, Switch IC;",
	"jn, A, Start, B;",
	"jp, B, Start, A;",
	"V,v",`BUILD_DATE
};
`else
localparam CONF_STR = 
{
	"MEMTEST;;",
	"J1, Reset Freq, Reset Test, Switch IC;",
	"jn, A, Start, B;",
	"jp, B, Start, A;",
	"V,v",`BUILD_DATE
};
`endif

reg  [10:0] ps2_key;
wire [15:0] joystick_0;
`ifdef MISTER_DE25
// the board's SDRAM is always 128 MB in two chips, whatever the host reports
wire  [1:0] sdram_sz = 2'd3;
`else
wire  [1:0] sdram_sz;
`endif
reg   [1:0] sdram_chip = 2'h0;
wire        scandoubler;

hps_io #(.CONF_STR(CONF_STR)) hps_io
(
	.clk_sys(CLK_50M),
	.HPS_BUS(HPS_BUS),

	.status(status),
	.buttons(buttons),
`ifndef MISTER_DE25
	.sdram_sz(sdram_sz),
`endif
	
	.forced_scandoubler(scandoubler),

	.joystick_0(joystick_0),
	.ps2_key(ps2_key),
	.ps2_kbd_led_use(0),
	.ps2_kbd_led_status(0)
);


///////////////////////////////////////////////////////////////////
`ifdef MEMTEST_DDRLAT
// The ddrlat bench (rtl/ddrlat.sv, DDRLAT.md): 125 MHz DDR master, results shown by rtl/ddrlat_vid.sv.
// The SDRAM tester is not built here: the SDRAM's pins idle.
wire clk_1x, clk_2x, locked;
`ifdef MISTER_DE25
pll pll(.refclk(CLK_50M), .rst(1'b0), .outclk_0(clk_1x), .outclk_1(clk_2x), .locked(locked));
`else
ddrlat_pll pll(.refclk(CLK_50M), .rst(1'b0), .outclk_0(clk_1x), .outclk_1(clk_2x), .locked(locked));
`endif

assign SDRAM_CLK  = 1'b0;
assign SDRAM_CKE  = 1'b0;
assign SDRAM_A    = 13'd0;
assign SDRAM_BA   = 2'd0;
assign SDRAM_DQ   = 16'hZZZZ;
assign {SDRAM_DQML, SDRAM_DQMH, SDRAM_nCS, SDRAM_nCAS, SDRAM_nRAS, SDRAM_nWE} = 6'b111111;

`ifdef MISTER_DE25_DDRAM2
localparam DL_HAS_B = 1;
`else
localparam DL_HAS_B = 0;
`endif

// controls on CLK_50M: Run, the port, the input size, the page (0-4), the page cycle
reg   [2:0] dl_page = 0;
reg         dl_port_t = 0, dl_vm_t = 0, dl_run_t = 0, dl_old_run = 0, dl_old_stb = 0;
reg  [15:0] dl_old_joy = 0;
reg  [27:0] dl_cyc = 0;
wire        dl_port = DL_HAS_B ? ~(status[1] ^ dl_port_t) : 1'b0;
wire        dl_vm   = status[2] ^ dl_vm_t;
wire  [2:0] dl_pnext = (dl_page == 3'd4) ? 3'd0 : dl_page + 1'd1;
wire  [2:0] dl_pprev = (dl_page == 3'd0) ? 3'd4 : dl_page - 1'd1;
always @(posedge CLK_50M) begin
	dl_old_run <= status[4];
	dl_old_stb <= ps2_key[10];
	dl_old_joy <= joystick_0;
	if (status[4] & ~dl_old_run) dl_run_t <= ~dl_run_t;
	if (dl_old_stb != ps2_key[10] && ps2_key[9]) begin
		case (ps2_key[7:0])
			'h5a: dl_run_t <= ~dl_run_t;
			'h74: dl_page <= dl_pnext;
			'h6b: dl_page <= dl_pprev;
			'h4d: dl_port_t <= ~dl_port_t;
			'h2a: dl_vm_t <= ~dl_vm_t;
			default: ;
		endcase
	end
	if (joystick_0[0] & ~dl_old_joy[0]) dl_page <= dl_pnext;
	if (joystick_0[1] & ~dl_old_joy[1]) dl_page <= dl_pprev;
	if (joystick_0[4] & ~dl_old_joy[4]) dl_run_t <= ~dl_run_t;
	if (joystick_0[5] & ~dl_old_joy[5]) dl_port_t <= ~dl_port_t;
	if (joystick_0[6] & ~dl_old_joy[6]) dl_vm_t <= ~dl_vm_t;
	dl_cyc <= (status[3] && dl_cyc != 28'd199_999_999) ? dl_cyc + 1'd1 : 28'd0;
	if (dl_cyc == 28'd199_999_999) dl_page <= dl_pnext;
end

// into clk_2x: Run as a toggle, the port and the size as levels, the reset
reg   [2:0] dl_run_s = 0;
reg   [1:0] dl_port_s = 0, dl_vm_s = 0, dl_rst_s = 2'b11;
always @(posedge clk_2x) begin
	dl_run_s  <= {dl_run_s[1:0], dl_run_t};
	dl_port_s <= {dl_port_s[0], dl_port};
	dl_vm_s   <= {dl_vm_s[0], dl_vm};
	dl_rst_s  <= {dl_rst_s[0], RESET | ~locked};
end

wire        dl_busy, dl_fb_en;
wire [10:0] dl_raddr;
wire [31:0] dl_rdata;
wire        videoclk;

assign DDRAM_CLK = clk_2x;
`ifdef MISTER_DE25_DDRAM2
assign DDRAM2_CLK = clk_2x;
`endif

ddrlat #(.HAS_B(DL_HAS_B)) ddrlat
(
	.clk(clk_2x),
	.rst(dl_rst_s[1]),
	.start(dl_run_s[2] ^ dl_run_s[1]),
	.port(dl_port_s[1]),
	.in_w(dl_vm_s[1] ? 12'd320 : 12'd640),
	.in_h(dl_vm_s[1] ? 12'd240 : 12'd480),
	.busy(dl_busy),
	.fb_en(dl_fb_en),
	.rclk(videoclk),
	.raddr(dl_raddr),
	.rdata(dl_rdata),
	.a_busy(DDRAM_BUSY),
	.a_bc(DDRAM_BURSTCNT),
	.a_addr(DDRAM_ADDR),
	.a_dout(DDRAM_DOUT),
	.a_dv(DDRAM_DOUT_READY),
	.a_rd(DDRAM_RD),
	.a_din(DDRAM_DIN),
	.a_be(DDRAM_BE),
	.a_we(DDRAM_WE),
`ifdef MISTER_DE25_DDRAM2
	.b_busy(DDRAM2_BUSY),
	.b_bc(DDRAM2_BURSTCNT),
	.b_addr(DDRAM2_ADDR),
	.b_dout(DDRAM2_DOUT),
	.b_dv(DDRAM2_DOUT_READY),
	.b_rd(DDRAM2_RD),
	.b_din(DDRAM2_DIN),
	.b_be(DDRAM2_BE),
	.b_we(DDRAM2_WE)
`else
	.b_busy(1'b1),
	.b_bc(),
	.b_addr(),
	.b_dout(64'd0),
	.b_dv(1'b0),
	.b_rd(),
	.b_din(),
	.b_be(),
	.b_we()
`endif
);

assign LED_USER = dl_busy;

// the published framebuffer, N64's "Clean HDMI" shape (N64.sv:196-202), during P5 only
`ifdef MISTER_FB
assign FB_EN          = dl_fb_en;
assign FB_FORMAT      = 5'b00110;
assign FB_WIDTH       = 12'd640;
assign FB_HEIGHT      = 12'd480;
assign FB_BASE        = 32'h3100_0000;
assign FB_STRIDE      = 14'd4096;
assign FB_FORCE_BLANK = 1'b0;
`endif

`ifdef MISTER_DE25
pll2 pll2
(
	.refclk(PLL_REFCLK),
	.rst(PLL_REFRST),
	.clk_fab(CLK_50M),
	.outclk_0(videoclk),
	.locked()
);
`else
vpll vpll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(videoclk)
);
`endif

assign CLK_VIDEO = videoclk;

reg   [1:0] dl_vm_v = 0, dl_port_v = 0;
reg   [5:0] dl_page_v = 0;
always @(posedge videoclk) begin
	dl_vm_v   <= {dl_vm_v[0], dl_vm};
	dl_port_v <= {dl_port_v[0], dl_port};
	dl_page_v <= {dl_page_v[2:0], dl_page};
end

ddrlat_vid ddrlat_vid
(
	.clk(videoclk),
	.mode(dl_vm_v[1]),
	.page(dl_page_v[5:3]),
	.bank(dl_port_v[1]),
	.raddr(dl_raddr),
	.rdata(dl_rdata),
	.ce(CE_PIXEL),
	.hs(VGA_HS),
	.vs(VGA_VS),
	.de(VGA_DE),
	.r(VGA_R),
	.g(VGA_G),
	.b(VGA_B)
);
`else
`ifdef MISTER_DE25
// One fixed IOPLL (de25/core_casc, de25/rtl/pll.sv): no run-time frequency steps, no auto mode.
wire clk_ram, clk_ram_ph, locked;

pll pll
(
	.refclk(PLL_CASCCLK),
	.rst(1'b0),
	.clk_fab(CLK_50M),
	.permit_cal(PLL_CASCLOCKED),
	.outclk_0(clk_ram),
	.outclk_1(clk_ram_ph),
	.locked(locked)
);

wire [31:0] passcount, failcount;

// recfg only resets the test here, held for 256 clocks
reg         recfg = 0;
reg   [7:0] cfg_cnt = 0;
reg  [31:0] min = 0, sec = 0;
reg         old_stb = 0;
reg  [15:0] old_joy = 0;
reg  [15:0] mins = 0;
reg  [15:0] secs = 0;
wire        auto = 0;

always @(posedge CLK_50M) begin
	if(recfg) begin
		cfg_cnt <= cfg_cnt + 1'd1;
		if(&cfg_cnt) recfg <= 0;
	end

	if(recfg) begin
		{min, mins} <= 0;
		{sec, secs} <= 0;
	end else begin
		min <= min + 1;
		if(min == 2999999999) begin
			min <= 0;
			if(mins[3:0]<9) mins[3:0] <= mins[3:0] + 1'd1;
			else begin
				mins[3:0] <= 0;
				if(mins[7:4]<9) mins[7:4] <= mins[7:4] + 1'd1;
				else begin
					mins[7:4] <= 0;
					if(mins[11:8]<9) mins[11:8] <= mins[11:8] + 1'd1;
					else begin
						mins[11:8] <= 0;
						if(mins[15:12]<9) mins[15:12] <= mins[15:12] + 1'd1;
						else mins[15:12] <= 0;
					end
				end
			end
		end
		sec <= sec + 1;
		if(sec == 4999999) begin
			sec <= 0;
			secs <= secs + 1'd1;
		end
	end

	old_stb <= ps2_key[10];
	old_joy <= joystick_0;
	if(old_stb != ps2_key[10] || old_joy != joystick_0) begin
		cfg_cnt <= 0;
		if(ps2_key[9] || joystick_0) begin
			// Up/Down (frequency steps) do nothing; Enter, A and buttons 1, 2 reset the test
			if(ps2_key[7:0] == 'h5a || ps2_key[7:0] == 'h1c || (~old_joy[4] && joystick_0[4]) || (~old_joy[5] && joystick_0[5]))
				recfg <= 1;
			if(ps2_key[7:0] == 'h21 || (~old_joy[6] && joystick_0[6])) begin
				recfg <= 1;
				if (sdram_chip == 2) sdram_chip <= 0; else sdram_chip <= sdram_chip + 1'd1;
			end
		end
	end

	if(status[0] | buttons[1]) begin
		recfg <= 1;
		sdram_chip <= 0;
	end
end

// The SDRAM clock as built, measured: clk_ram cycles per 100 us of CLK_50M, counted in BCD
function [19:0] bcd_inc(input [19:0] v);
	integer i;
	reg c;
	begin
		bcd_inc = v;
		c = 1'b1;
		for(i = 0; i < 5; i = i + 1) if(c) begin
			if(v[i*4 +: 4] == 4'd9) bcd_inc[i*4 +: 4] = 4'd0;
			else begin
				bcd_inc[i*4 +: 4] = v[i*4 +: 4] + 4'd1;
				c = 1'b0;
			end
		end
	end
endfunction

reg  [12:0] gate_cnt = 0;
reg         gate_tg = 0;
always @(posedge CLK_50M) begin
	gate_cnt <= (gate_cnt == 13'd4999) ? 13'd0 : gate_cnt + 1'd1;
	if(gate_cnt == 13'd4999) gate_tg <= ~gate_tg;
end

reg   [2:0] gate_s = 0;
reg  [19:0] f_cnt = 0, f_meas = 0;
always @(posedge clk_ram) begin
	gate_s <= {gate_s[1:0], gate_tg};
	f_cnt  <= bcd_inc(f_cnt);
	if(gate_s[2] ^ gate_s[1]) begin
		f_meas <= f_cnt;
		f_cnt  <= 20'd1;
	end
end

// three digits as the DE10 shows them: MHz from 100 up ("101"), else tenths of MHz ("859" = 85.9)
wire [11:0] freq_bcd = |f_meas[19:16] ? f_meas[19:8] : f_meas[15:4];
`else
wire clk_ram, locked;

pll pll
(
	.*,
	.refclk(CLK_50M),
	.rst(pll_reset | RESET),
	.outclk_0(clk_ram)
);

wire        mgmt_waitrequest;
reg         mgmt_write;
reg  [5:0]  mgmt_address;
reg  [31:0] mgmt_writedata;
wire [63:0] reconfig_to_pll;
wire [63:0] reconfig_from_pll;

pll_cfg pll_cfg
(
	.*,
	.mgmt_clk(CLK_50M),
	.mgmt_reset(RESET),
	.mgmt_read(0),
	.mgmt_readdata()
);

reg recfg = 0;
reg pll_reset = 0;

wire [31:0] cfg_param[256] =
'{ //      M         K          C
	'h167, 'h00808, 'hB33332DD, 'h20302,
	'h160, 'h00808, 'h00000001, 'h20302,
	'h150, 'h20807, 'h00000001, 'h20302,
	'h149, 'h00404, 'hF0A3D6B4, 'h20201,
	'h148, 'h00404, 'hE147ADBF, 'h20201,
	'h147, 'h00404, 'hD1EB851F, 'h20201,
	'h146, 'h00404, 'hC28F5C29, 'h20201,
	'h145, 'h00404, 'hB33332DD, 'h20201,
	'h144, 'h00404, 'hA3D709E8, 'h20201,
	'h143, 'h00404, 'h947AE148, 'h20201,
	'h142, 'h00404, 'h851EB852, 'h20201,
	'h141, 'h00404, 'h75C28F06, 'h20201,
	'h140, 'h00707, 'h00000001, 'h20302,
	'h139, 'h00404, 'h570A3D71, 'h20201,
	'h138, 'h00404, 'h47AE147B, 'h20201,
	'h137, 'h00404, 'h3851EA2E, 'h20201,
	'h136, 'h00404, 'h28F5C239, 'h20201,
	'h135, 'h00404, 'h1999999A, 'h20201,
	'h134, 'h00505, 'hB851EB2F, 'h00202,
	'h133, 'h00505, 'hA3D709E8, 'h00202,
	'h132, 'h00505, 'h8F5C28F6, 'h00202,
	'h131, 'h00505, 'h7AE14758, 'h00202,
	'h130, 'h00505, 'h66666611, 'h00202,
	'h129, 'h00505, 'h51EB851F, 'h00202,
	'h128, 'h00505, 'h3D70A381, 'h00202,
	'h127, 'h00505, 'h28F5C239, 'h00202,
	'h126, 'h00505, 'h147AE148, 'h00202,
	'h125, 'h00505, 'h00000001, 'h00202,
	'h124, 'h20504, 'hEB851E62, 'h00202,
	'h123, 'h20504, 'hD70A3D71, 'h00202,
	'h122, 'h20504, 'hC28F5C29, 'h00202,
	'h121, 'h20504, 'hAE147A8B, 'h00202,
	'h120, 'h00707, 'h66666611, 'h00303,
	'h110, 'h20706, 'h333332DD, 'h00303,
	'h100, 'h00404, 'h00000001, 'h00202,
	 'h90, 'h00707, 'h66666666, 'h00404,
	 'h80, 'h00707, 'h66666666, 'h20504,
	 'h70, 'h00707, 'h00000001, 'h00505,
	 'h69, 'h00404, 'h47AE147B, 'h00303,
	 'h68, 'h00404, 'h28F5C28F, 'h00303,
	 'h67, 'h00505, 'hB851EB85, 'h00404,
	 'h66, 'h00505, 'h8F5C28F6, 'h00404,
	 'h65, 'h20706, 'h00000001, 'h00505,
	 'h64, 'h00606, 'hCCCCCCCD, 'h00505,
	 'h63, 'h00606, 'h9999999A, 'h00505,
	'h625, 'h00404, 'hC0000000, 'h20403,
	 'h62, 'h00606, 'h66666666, 'h00505,
	 'h61, 'h00606, 'h33333333, 'h00505,
	 'h60, 'h00404, 'h66666611, 'h20403,
	 'h59, 'h00404, 'h428F5C29, 'h20403,
	 'h58, 'h00404, 'h1EB851EC, 'h20403,
	 'h57, 'h20504, 'h1EB851EC, 'h00404,
	 'h56, 'h00505, 'h147AE148, 'h20504,
	 'h55, 'h00404, 'hCCCCCCCD, 'h00404,
	 'h54, 'h00404, 'hA3D709E8, 'h00404,
	 'h53, 'h00404, 'h7AE14758, 'h00404,
	 'h52, 'h00404, 'h51EB851F, 'h00404,
	 'h51, 'h00404, 'h28F5C239, 'h00404,
	 'h50, 'h00404, 'h00000001, 'h00404,
	 'h49, 'h00404, 'hD1EB851F, 'h20504,
	 'h48, 'h00404, 'hA3D709E8, 'h20504,
	 'h47, 'h00404, 'h75C28F06, 'h20504,
	 'h46, 'h00404, 'h47AE147B, 'h20504,
	 'h45, 'h00404, 'h1999999A, 'h20504
};

reg   [5:0] pos  = 0;
reg  [15:0] mins = 0;
reg  [15:0] secs = 0;
reg         auto = 0;

always @(posedge CLK_50M) begin
	reg  [7:0] state = 0;
	integer    min = 0, sec = 0;
	reg        old_stb = 0;
	reg [15:0] old_joy = 0;

	mgmt_write <= 0;

	if(((locked && !mgmt_waitrequest) || pll_reset) && recfg) begin
		state <= state + 1'd1;
		if(!state[2:0]) begin
			case(state[7:3])
				// Start
				0: begin
						mgmt_address   <= 0;
						mgmt_writedata <= 0;
						mgmt_write     <= 1;
					end

				// M
				1: begin
						mgmt_address   <= 4;
						mgmt_writedata <= cfg_param[{pos, 2'd1}];
						mgmt_write     <= 1;
					end

				// K
				2: begin
						mgmt_address   <= 7;
						mgmt_writedata <= cfg_param[{pos, 2'd2}];
						mgmt_write     <= 1;
					end

				// N
				3: begin
						mgmt_address   <= 3;
						mgmt_writedata <= 'h10000; //N-counter is bypassed
						mgmt_write     <= 1;
					end

				// C0
				4: begin
						mgmt_address   <= 5;
						mgmt_writedata <= cfg_param[{pos, 2'd3}];
						mgmt_write     <= 1;
					end

				// Charge pump
				5: begin
						mgmt_address   <= 9;
						mgmt_writedata <= 1;
						mgmt_write     <= 1;
					end

				// Bandwidth
				6: begin
						mgmt_address   <= 8;
						mgmt_writedata <= 7;
						mgmt_write     <= 1;
					end

				// Apply
				7: begin
						mgmt_address   <= 2;
						mgmt_writedata <= 0;
						mgmt_write     <= 1;
					end

				8: pll_reset <= 1;
				9: pll_reset <= 0;

				10: recfg <= 0;
			endcase
		end
	end

	if(recfg) begin
		{min, mins} <= 0;
		{sec, secs} <= 0;
	end else begin
		min <= min + 1;
		if(min == 2999999999) begin
			min <= 0;
			if(mins[3:0]<9) mins[3:0] <= mins[3:0] + 1'd1;
			else begin
				mins[3:0] <= 0;
				if(mins[7:4]<9) mins[7:4] <= mins[7:4] + 1'd1;
				else begin
					mins[7:4] <= 0;
					if(mins[11:8]<9) mins[11:8] <= mins[11:8] + 1'd1;
					else begin
						mins[11:8] <= 0;
						if(mins[15:12]<9) mins[15:12] <= mins[15:12] + 1'd1;
						else mins[15:12] <= 0;
					end
				end
			end
		end
		sec <= sec + 1;
		if(sec == 4999999) begin
			sec <= 0;
			secs <= secs + 1'd1;
		end
	end

	old_stb <= ps2_key[10];
	old_joy <= joystick_0;
	if(old_stb != ps2_key[10] || old_joy != joystick_0) begin
		state <= 0;
		if(ps2_key[9] || joystick_0) begin
			if((ps2_key[7:0] == 'h75 || (~old_joy[3] && joystick_0[3])) && pos > 0) begin
				recfg <= 1;
				pos <= pos - 1'd1;
				auto <= 0;
			end
			if((ps2_key[7:0] == 'h72 || (~old_joy[2] && joystick_0[2]))  && pos < 63) begin
				recfg <= 1;
				pos <= pos + 1'd1;
				auto <= 0;
			end
			if(ps2_key[7:0] == 'h5a || (~old_joy[4] && joystick_0[4])) begin
				recfg <= 1;
				auto <= 0;
			end
			if(ps2_key[7:0] == 'h1c || (~old_joy[5] && joystick_0[5])) begin
				recfg <= 1;
				pos <= 0;
				auto <= 1;
			end
			if(ps2_key[7:0] == 'h21 || (~old_joy[6] && joystick_0[6])) begin
				recfg <= 1;
				if (sdram_chip == 2) sdram_chip <= 0; else sdram_chip <= sdram_chip + 1'd1;
			end
		end
	end

	if(auto && (failcount && passcount) && !recfg && pos < 63) begin
		recfg <= 1;
		pos <= pos + 1'd1;
	end
	
	if(status[0] | buttons[1]) begin
		recfg <= 1;
		pos <= 0;
		auto <= 1;
		sdram_chip <= 0;
	end
end


`endif

///////////////////////////////////////////////////////////////////
assign SDRAM_CKE = 1;

reg reset = 0;
`ifdef MISTER_DE25
// recfg, RESET and the PLL's locked come from other clocks: two flops each
reg   [1:0] recfg_s = 0, reset_s = 0, locked_s = 0;
integer     timeout = 0;
always @(posedge clk_ram) begin
	recfg_s  <= {recfg_s[0], recfg};
	reset_s  <= {reset_s[0], RESET};
	locked_s <= {locked_s[0], locked};

	if(timeout) timeout <= timeout - 1;
	reset <= |timeout;

	if((recfg_s[1] || ~locked_s[1]) && (timeout < 1000000)) timeout <= 1000000;

	if(reset_s[1]) timeout <= 100000000;
end
`else
always @(posedge clk_ram) begin
	integer timeout;

	if(timeout) timeout <= timeout - 1;
	reset <= |timeout;

	if((recfg || ~locked) && (timeout < 1000000)) timeout <= 1000000;

	if(RESET) timeout <= 100000000;
end

wire [31:0] passcount, failcount;
`endif
tester my_memtst
(
	.clk(clk_ram),
`ifdef MISTER_DE25
	.clk_ph(clk_ram_ph),
`endif
	.rst_n(~reset),
	.sz(sdram_sz),
	.chip(sdram_chip),
	.passcount(passcount),
	.failcount(failcount),
	.DRAM_CLK(SDRAM_CLK),
	.DRAM_DQ(SDRAM_DQ),
	.DRAM_ADDR(SDRAM_A),
	.DRAM_LDQM(SDRAM_DQML),
	.DRAM_UDQM(SDRAM_DQMH),
	.DRAM_WE_N(SDRAM_nWE),
	.DRAM_CS_N(SDRAM_nCS),
	.DRAM_RAS_N(SDRAM_nRAS),
	.DRAM_CAS_N(SDRAM_nCAS),
	.DRAM_BA_0(SDRAM_BA[0]),
	.DRAM_BA_1(SDRAM_BA[1])
);


///////////////////////////////////////////////////////////////////
wire videoclk;

`ifdef MISTER_DE25
// the DE10's vpll (27 MHz) as a second fixed IOPLL (de25/vid_mhz, de25/rtl/pll2.sv)
// It sits at an HVIO site: it takes the reference that runs from user mode (de25/README.md, Clocks and resets)
pll2 pll2
(
	.refclk(PLL_REFCLK),
	.rst(PLL_REFRST),
	.clk_fab(CLK_50M),
	.outclk_0(videoclk),
	.locked()
);
`else
vpll vpll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(videoclk)
);
`endif

assign CLK_VIDEO = videoclk;

wire [1:0] b, r, g;
vgaout showrez
(
	.clk(videoclk),
	.scandoubler(scandoubler),
	.rez1({sdram_sz, passcount[27:0]}),
	.rez2(failcount),
	.rez3((sdram_sz == 3) ? ~sdram_chip : 2'b00),
	.bg(6'b000001),
`ifdef MISTER_DE25
	.freq({4'hF, freq_bcd}),
`else
	.freq(16'hF000 | cfg_param[{pos, 2'd0}][11:0]),
`endif
	.elapsed(mins),
	.mark(8'h80 >> {~auto, secs[2:0]}),
	.ce(CE_PIXEL),
	.hs(VGA_HS),
	.vs(VGA_VS),
	.de(VGA_DE),
	.b(b),
	.r(r),
	.g(g)
);

assign VGA_B  = {4{b}};
assign VGA_R  = {4{r}};
assign VGA_G  = {4{g}};
`endif

endmodule
