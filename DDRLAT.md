# ddrlat: a DDR traffic bench for the N64 DE25 port (gate G0b)

This branch (`de25-memtest-ddrlat`) turns MemTest into `ddrlat`. It measures the core-side DDR ports the way the
N64 core's `DDR3Mux` uses them, on the DE25-Nano (`DDRAM`, the HPS memory, and `DDRAM2`, the fabric-side LPDDR4)
and on the DE10-Nano (`DDRAM` only). The N64 port's specification (N64_MiSTer `de25/SPEC.md`, section 2.4, gate G0)
says why and which decision each figure feeds.

- `memtest_DE25.qsf` (Quartus Prime Pro, `de25/tools/build.sh memtest_DE25`) and `memtest.qsf` (Quartus 17, DE10)
  both set `MEMTEST_DDRLAT`. The SDRAM tester is not built in this branch; the SDRAM pins idle.
- Framework: Template_MiSTer `de25-framework` 8b290c9 (`sys/`, `de25/`, `docs/`, `tb/`).
- Files: `rtl/ddrlat.sv` (the master, the phases, the results RAM), `rtl/ddrlat_vid.sv` (the picture),
  `rtl/ddrlat_pll.v` (DE10 clocks), `de25/rtl/pll.sv` with `de25/core_mhz` (DE25 clocks), `tb/ddrlat_tb.sv`
  and `tb/ddrlat.sh` (the bench).

## Clocks and the master

- The master runs on `clk_2x`, 125 MHz, N64's `clk_2x`. `DDRAM_CLK` and `DDRAM2_CLK` are that clock. The core PLL
  also makes 62.5 MHz (`clk_1x`), unused.
- One in-order master, as `DDR3Mux`: one command, then one idle cycle, then the next; one read in flight; every
  write in the timed phases is a single beat. A write ends when it is accepted; a read when its last word arrives.
- Addresses are core word addresses, the same on both ports (byte `0x3000_0000` up is word `0x0600_0000`, the
  N64 core's RDRAM window; on `DDRAM2` it is 768 MB into the 1 GiB).

| Region (byte) | Size | Use |
|---|---|---|
| `0x3000_0000` | 8 MB | filled with a pattern; P1 and P4 reads |
| `0x3100_0000` | 1.9 MB | the published framebuffer, P5's port-A stream (port A only) |
| `0x3200_0000` | 8 MB | P2 |
| `0x3280_0000` | 8 MB | P3 |
| `0x3300_0000` | 8 MB | P4 colour writes |
| `0x3380_0000` | 8 MB | P4 Z writes |

Every word written is `{~(a ^ s), a + s}` (`a` the word address, `s` a salt from a per-run seed), so every read is
checked: P1 and P4 reads against the fill, P2 by reading back all it wrote (random: the address sequence replayed),
P3 by its own read, P4 and P5 by reading back the colour and Z words written. A differing word counts one error.

## Controls and the picture

- OSD: Port (DE25: `DDRAM2` default, or `DDRAM`), Input size (640x480 default, or 320x240), Page cycle (off, or
  the next page every 4 s, for unattended screenshots), Run.
- Pad: button A Run, B toggles the port, X toggles the input size, right and left the page. Keyboard: Enter Run,
  P port, V input size, the arrows the page.
- The picture is the scaler's input. 640x480 at 59.94 Hz (27 MHz, 858 x 525) or 320x240 at 60.05 Hz (13.5 MHz,
  858 x 262): the N64's two common sizes, so the scaler loads the port as it would for N64. It shows the results
  RAM as hex: a header row, then 32 rows of 4 words. The cyan column is the first word's address.
- Header row: three digits (port bank 1 = `DDRAM2`, 0 = `DDRAM`; page; input size 0 = 640x480, 1 = 320x240), then
  words `0x002` (state), `0x006` (errors), `0x004`, `0x005` (input width and height at the run) of the bank shown.
- The bank shown is the selected port's. Pages 0 to 4 hold everything (below).

## A run

Run does, on the selected port: clear the bank, fill, P1 (8 lengths), P2 sequential and random, P3, P4, then P5
(three ways). The state word shows the phase while it runs and ends `xxxx0F00`
(`xxxx` the run count; bits 11:8 count 0 fill, 1 P1, 2-5 P2 and its check, 6 P3, 7-8 P4, 9-10 P5). A non-zero digit in bits 15:12 is an abort: 1 a command never accepted, 2 a read never
answered, each within 2^24 cycles (134 ms).

- **P1 reads**: 65,536 per length 1, 2, 4, 16, 32, 96, 176, 255, at random word addresses in 8 MB (lengths 2 and 4
  aligned to their size, as N64's cache fills are; longer ones kept inside the region). Per length, RD-accepted
  to first word and to last word, in `clk_2x` cycles: min, max, sum. For lengths 1, 2 and 4, a histogram of
  RD-accepted to last word: bins 0 to 126 of one cycle, bin 127 everything later.
- **P2 single-beat writes**: 2^20 at sequential addresses, then 2^20 at random ones. Writes, total cycles, and the
  cycles a write waited with BUSY high. Writes per second = writes x 125e6 / total cycles.
- **P3 read after writes**: 4096 rounds of 16 single-beat writes to one 32-byte line (each word four times, two
  bytes enabled each time, the other six bytes carrying the inverse), then a 4-word read of the line.
- **P4 N64 mix**: 4096 rounds of 16 colour writes, RD4, 16 Z writes, RD4, RD32, 16 colour, RD4, 16 Z, RD4, RD96
  (32 colour and 32 Z writes, four 4-word reads, one 32-word and one 96-word read, all reads random in the filled
  region). Cycles per round (min, max, sum) and the 4-word reads' RD-to-last-word latency.
- **P5 port-A coupling**: P4 again, with `FB_EN` on (640x480, 32 bpp, stride 4096, base `0x3100_0000`, the N64
  build's "Clean HDMI" shape), after 134 ms for the scaler to switch to it. Three ways:
  - way 0, no stream;
  - way 1, a framebuffer-shaped stream on port A through the in-order master: sequential single-beat writes,
    9.2 M a second (640 x 480 x 60 / 2), into the published framebuffer. A tick adds one to a client queue of 1024
    (DDR3Mux's VI FIFO); a tick on a full queue is lost and counted. The master takes a stream write and a program
    operation in turn while the queue is not empty;
  - way 2, the same stream through a 1024-deep posted FIFO in front of port A (the N64 port's `n64_ddr_apost`):
    a write on A is accepted when the FIFO has room and drains to `DDRAM` in order; a read on A waits until the
    FIFO is empty. With the port set to `DDRAM`, P4's own writes go through it too (the fallback build's shape).

The frame (`FB_EN`) stays on through the three ways; the counters show again when the run ends.

## The results (bank = port: `0x400` up is `DDRAM2`, `0x000` up `DDRAM`; offsets below are within the bank)

Page 0, `0x000`: the header. `+0` magic `DD1A0001`, `+1` port, `+2` state, `+3` seed, `+4`/`+5` the input size at
the run, `+6` data errors in all, `+7` bit 1 the build has `DDRAM2`, `+8`/`+9` the framebuffer size, `+A`..`+E`
the sizes (log2: region words, P1 samples, P2 writes, P3 rounds, P4 rounds), `+F` the clock in MHz.

Every other record is 16 words:

| + | P1 (`0x080` + 16 x length index) | P2 (`0x010` seq, `0x020` random) | P3 (`0x030`) | P4 (`0x040`), P5 (`0x050`, `0x060`, `0x070` ways 0-2) |
|---|---|---|---|---|
| 0 | id: step, length index | id | id | id: step, way |
| 1 | samples | writes | rounds | rounds |
| 2 | data errors | data errors | data errors | data errors (verify pass included) |
| 3, 4 | min, max RD to first word | | min, max RD to first word | min, max cycles per round |
| 5, 6 | sum RD to first word (lo, hi) | | sum | sum cycles per round (lo, hi) |
| 7, 8 | min, max RD to last word | | min, max RD to last word | min, max RD4 RD to last word |
| 9, A | sum RD to last word (lo, hi) | | sum | sum RD4 RD to last word |
| B | | cycles waiting with BUSY high | | P5: stream writes issued |
| C, D | | total cycles (lo, hi) | | P5: stream writes lost; highest client queue |
| E | | | | P5: highest posted-FIFO fill |
| F | | | | P5: cycles a write waited on a full FIFO |

Pages 2, 3, 4 (`0x100`, `0x180`, `0x200`): the histograms of lengths 1, 2 and 4, bin n at `+n`.

From the histograms: mean = sum / samples (record word 9), p50 and p99 by accumulating bins, and the fraction
over G1's `L_floor` (N64 SPEC section 2.4) by summing the bins above it.

## The bench

`tb/ddrlat.sh` (Icarus 12 and Verilator 5, or the `r513-vl:local` container): Verilator lint of both modules,
then `tb/ddrlat_tb.sv` with the sizes scaled down (regions of 1024 words, 32 samples a length, 1024 P2 writes,
16 rounds). Two DDRAM-shaped models: read latency L (first word sampled L edges after the accept, then one word
a cycle) and write cost W (BUSY high W-1 cycles after each accepted write). For L 4, 5, 13, 32, 64 and W 1, 2, 3,
9, 32, on both ports, every record word reads its closed form:

- P1: first = L, last = L + length - 1, sums = samples x those; the histogram's one bin holds every sample (L 130
  puts it in bin 127);
- P2: total = 2 + (N - 1) max(2, W), waiting = (N - 1)(max(2, W) - 2);
- P3: first L, last L + 3; P4 and P5 way 0: a round is 6L + 154 + 60 max(2, W) + 4 max(1, W - 1) cycles;
- a model that corrupts every 97th word it returns gives exactly that many errors, on either port;
- with port A held 2,500 of every 4,000 cycles, way 2's longest round and queue are below way 1's.

It also writes one frame of each picture size as PPM (`build/ddrlat_tb/`).
