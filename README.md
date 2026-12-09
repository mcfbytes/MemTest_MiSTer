# MemTest - Utility to test SDRAM daughter board.

## Memtest screen:

![MemTest screen](img/memtest.png)

 1. Auto mode indicator (animated),
 2. Test time passed in minutes,
 3. Current memory module frequency in MHz,
 4. Memory module size:
    * 0 - no memory board detected
    * 1 - 32 MB
    * 2 - 64 MB
    * 3 - 128 MB
 5. Number of of passed test cycles (each cycle is 32 MB),
 6. Number of failed tests.

## Controls (keyboard)
* Up - increase frequency
* Down - decrease frequency
* Enter - reset the test
* C - on 128MB module switches between chips.
* A - auto mode, detecting the maximum frequency for module being tested. Test starts from maximum frequency.
With every error frequency will be decreased.

## Controls (gamepad)
* Up - increase frequency
* Down - decrease frequency
* Start - reset the test
* B - on 128MB module switches between chips.
* A - auto mode, detecting the maximum frequency for module being tested. Test starts from maximum frequency.
With every error frequency will be decreased.

Test is passed if amount of errors is 0. For quick test let it run for 10 minutes in auto mode. If you want to be sure, let it run for 1-2 hours.
Board should pass at least 130 MHz clock test. Any higher clock will assure the higher quality of the board.

## DE25-Nano

The DE25-Nano build (`memtest_DE25`) runs one of two testers, picked in `memtest_DE25.qsf`: the
NES-controller tester (macro `MEMTEST_NESCTL`, the default; next section) or MemTest's own, described
here. The clock and the SDRAM clock's phase are `de25/core_mhz`'s.

MemTest's own tester checks the board's own SDRAM (128 MB in two chips) at one fixed
setting, the one the PSX core uses on this board: 101.56 MHz, CAS latency 2, the SDRAM clock at
180 degrees. A pass here means the memory holds the PSX core's timing. The cycle is 9.85 ns and the
chip is rated for this latency down to 10 ns.

* The screen is the same. The frequency field shows the measured clock (about 101 MHz) and the size field 3.
* Up, Down and auto mode do nothing: the clock is fixed. Enter, A or Start resets the test.
* C (gamepad B) switches between both chips (size field 3), chip 1 (2) and chip 2 (1).
* The test is passed if the failed counter stays at 0 while the passed counter climbs. Each pass covers
  all 128 MB. Let it run 10 minutes for a quick check, 1-2 hours to be sure, with the board at the
  temperature it reaches in use.
* A failure means this board's SDRAM cannot hold that timing, so the PSX core cannot be trusted on it.

The build and the framework are described in `de25/README.md`.

### DE25-Nano: the NES-controller tester

`rtl/tester_nes.sv` drives NES_MiSTer's own SDRAM controller (`rtl/sdram_nes.sv`, NES's DE25 `rtl/sdram.sv`
unchanged but for its name and two parameters) the way the NES core does, at NES's clock
(`de25/core_mhz`: 85.909091 MHz, the SDRAM clock as a second output at its own phase). It finds the errors
the NES core would meet, faster than a game does. It covers what MemTest's own tester does not: a 1-clock
tRCD (ACTIVE to READ, 11.6 ns), single byte accesses with auto-precharge and byte masks, NES's opportunistic
refresh, and three channels in flight at once.

NES's controller addresses 32 MB of the first chip: 25-bit byte addresses, the row from bits 13:1, the column
from 22:14, the bank from 24:23. Each request is a level on `chN_rd` or `chN_wr` held until the controller is
done, as NES's CPU and PPU hold theirs. The controller refreshes only when a channel reads the other byte of the
word it read last (it then answers from its own copy), or when its `refresh` input is high at an idle moment.
NES drives `refresh` only while the core is paused, one pulse per PPU tick.

One loop, repeated forever, about 12 seconds (the passed counter counts loops):

* **Fill** all 32 MB with bytes from a hash of the address and the loop's seed: ch0 writes each word's low byte
  and ch1 its high byte, two byte-masked writes in flight at once. Every 16th word ch2 reads a finished word's
  two bytes back to back, which makes the controller refresh, at about NES's own rate.
* **A**: read all 32 MB back the same way and compare.
* **B**: random traffic, back to back. ch1 takes a random byte, writes its inverse, reads it, writes the true
  value, reads it, then reads the other byte of the word (a refresh). ch0 reads a random byte each slot and ch2
  every other slot, all compared to the hash. ch1's byte is never in the last word (bytes 0x1FFFFFE-F): after
  a write NES's controller marks its cache empty with that word address, so a read of it right after a write
  returns stale data. NES never addresses that word: all its SDRAM traffic stays below 0x1800000.
* **C**: 100 ms with one of three patterns, a different one each loop, then the whole 32 MB is read back and
  compared. Pattern 0 (hammer): ch1 alternates between two words in two rows, so the controller never refreshes
  and every other row goes 100 ms without refresh. Pattern 1 (paused): no requests, `refresh` pulsed as a paused
  NES pulses it. Pattern 2 (tight loop): ch1 reads both bytes of each of the two words, one refresh per word.

The screen: the passed counter's first digit shows the phases that found errors (1 fill or A, 2 B, 4 C after
pattern 0, 8 C after pattern 1 or 2; these add up), and its second digit the phase running (8 fill or A, 9 B,
A the 100 ms, B the read-back after it). The failed counter counts wrong bytes. The size and chip fields are
gone; C (gamepad B) only resets the test.

How to read a failure: errors in fill, A, B or C after patterns 1 and 2 are errors NES's own traffic can meet.
Errors only under 4 mean a row lost its data after 100 ms without refresh. Running NES code is very unlikely
to do that: every instruction fetch reads an opcode and the byte after it, and one in two such pairs share a
word, which refreshes. Internal RAM and CIRAM are in the SDRAM too (NES's `rtl/cart.sv`). So a 4 is a retention
margin finding, not an NES failure.

Variants, by macro in `memtest_DE25.qsf`: `MEMTEST_NES_RCD=2` gives the controller a 2-clock tRCD (NES: 1),
`MEMTEST_NES_CL=3` CAS latency 3 (NES: 2). The two may add up to 4 at most (the controller's state counter).
Removing `MEMTEST_NESCTL` builds MemTest's own tester.

### DE25-Nano: the SNES-controller tester

`rtl/tester_snes.sv` drives SNES_MiSTer's DE25 SDRAM controller (`rtl/sdram_snes.sv`, SNES's `rtl/sdram.sv`
unchanged but for its name) the way SNES.sv does, at SNES's clocks (`de25/core_mhz`: clk_mem 85.909091 MHz,
42.954545 MHz unused, clk_sys 21.477273 MHz, and the SDRAM clock at its own phase). Requests rise on clk_sys
edges from clk_sys registers, one clk_sys high; ch0's word is checked at the second clk_sys edge after its
request and ch1's at the third, where the core latches them. The cart download goes through a copy of SNES.sv's
download block (a refresh two clk_sys after each write, an idle refresh after 64 quiet clocks).

The controller uses chip 0's 32 MB: ch0 (cart ROM) banks 0 and 1, ch1 (WRAM) banks 2 and 3. It reads ch0 only
when the word changes; a re-read of the same word while `rfs1` is high is its only way to refresh.

One loop, repeated forever (about 9, 12 and 24 seconds in turn; the passed counter counts loops):

* **A**: a cart download of ch0's 16 MB (a word every 4 clk_sys, every 6 in the next loop, with a pause every
  4096 words), ch1's 16 MB written a word every 2 clk_sys as the WRAM clear writes, then all 32 MB read back
  (ch0 and ch1 on alternate clk_sys, never paired) and compared with a hash of the address and the loop's seed.
* **B**: every 4 clk_sys a ch0 read of a random word paired with a ch1 byte access on bank 2, and an unpaired ch0
  read between. ch1 per group: write the inverse of a byte, read a byte in another row, read the byte back, write
  the true value, read another row, read it back. A read paired with a write uses the controller's M6/M8 slots; a
  read paired with a read puts two ACTIVEs one clock (11.64 ns) apart, under the part's 12 ns tRRD.
* **C**: 1 s shaped as the SA-1: ch0 reads of new words every 2 clk_sys, ch1 groups as in B one clk_sys before a
  ch0 read every 8, and the S-CPU's refresh window (40 of every 1364 clk_sys) with an occasional re-read.
* **D**: 1 s of play-shaped traffic on a quarter of the rows (row bits 12:11 zero) with REFRESH only from the
  S-CPU window (5 re-reads a line); then no command at all for 1, 4 or 16 s (one per loop in turn); then all
  32 MB read back. Rows the traffic never touched hold their data by REFRESH alone.

The screen: the passed counter's first digit shows the phases that found errors (1 A, 2 B, 4 C, 8 D; they add
up), its second the phase running (8 A, 9 B, A C, B D). The failed counter has three fields: its first digit is
D's flags (1 after the 1 s pause, 2 after 4 s, 4 after 16 s, 8 in the play part), the next four digits the
refreshes in the last 64 ms of D's play part (decimal), the last three the wrong bytes in A to C (hex, FFF
saturated).

How to read a failure: a phase is clean when A, B and C show no wrong byte; D is a retention and refresh
measurement, not part of that rule. B alone failing, at every SDRAM clock phase, points at tRRD;
`SNES_DE25_CH1_LATE=1` in the qsf builds the controller's late-ch1 schedule (three clocks between the ACTIVEs).
A refresh count under 8192 per 64 ms is a finding to record, not a failure.
