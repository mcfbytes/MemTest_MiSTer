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

The DE25-Nano build (`memtest_DE25`) runs one of three testers, picked in `memtest_DE25.qsf`: the
N64-controller tester (macro `MEMTEST_N64CTL`, the default; last section), the NES-controller tester
(`MEMTEST_NESCTL`; next section) or MemTest's own, described here. The clock and the SDRAM clock's phase are `de25/core_mhz`'s.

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

### DE25-Nano: the N64-controller tester

`rtl/tester_n64.sv` drives N64_MiSTer's own SDRAM controller (`rtl/sdram_n64.sv`, N64's `rtl/sdram.sv` in its
DE25 form, unchanged but for its name) the way the N64 core does, at N64's SDRAM clock (`de25/core_mhz`:
62.5 MHz, the SDRAM clock as a second output at its own phase). It is the bench for the SDRAM clock phase of the
N64 port. The controller: CAS latency 2, burst 2 (one 32-bit word per access), tRCD 2 clocks, auto precharge on
every access, its own refresh, both 64 MB chips (`nCS` low chip 0, high chip 1).

N64 drives three ports and this tester the same two N64 uses:
* **ch1**, N64's SDRamMux: 32-bit reads in bursts, the next word requested when the controller's
  `ch1_reqprocessed` says the last one was taken, as SDRamMux does; and 32-bit writes with byte enables (the
  RDP's masked writes, the cart ROM copy). Its writes have auto precharge on both beats.
* **ch2**, N64's GB ROM download: 32-bit writes, a one-clock request with address and data held until
  `ch2_ready`. Its first beat has no auto precharge. It loses to ch1 when both wait.
* ch3 is unused, as in N64.

Each request is a one-clock pulse, as N64's are. Addresses: word index to N64 byte address with the chip, column
bit 9 and the bank taken from low index bits, so every pass, and the smallest simulation, covers both chips and
all banks.

One loop, repeated forever (the passed counter counts loops; about 17 s at 128 MB, INFERRED):
* **Fill** all 128 MB with words from a hash of the word index and the loop's seed: ch1 writes each even word,
  ch2 the odd one, both in flight at once.
* **Verify**: ch1 reads everything back in bursts of 1-256 words and compares; meanwhile ch2 rewrites random
  words with their own value.
* **B**, 2^19 groups: ch1 writes the inverse of a random word under random byte enables while ch2 writes the
  inverse of another; ch1 reads both back; both are restored (ch1 and ch2 again) and read back; then ch1 reads a
  random burst of 1-64 words while ch2 rewrites a random word with its own value.
* **Verify** again, as the first.

The screen: the passed counter's first digit shows where errors were found (1 a verify, 2 a word ch1 wrote under
byte enables, 4 a word ch2 wrote, 8 a random burst in B; they add up), its second digit what was found (1 a
wrong byte from chip 0, 2 from chip 1, 8 an access the controller never finished). The failed counter counts
wrong bytes and unfinished accesses. The third field is the loop's phase: 0 fill or first verify, 1 B, 3 the last
verify. C (gamepad B) only resets the test.

How to read a failure:
* Errors at some phases and none at others: the SDRAM clock phase is outside the window there. Pick the
  middle of the clean phases for the N64 core.
* 1, 2 and 8 at every phase, and 4 never: the chips may lose the second beat of a ch1 write, which comes one
  clock after a write with auto precharge to the same bank. That is the controller, not the phase.
* Only chip 1 (second digit 2): the second select (`SDRAM_nCS2`) or that chip.
* An 8 in the second digit: a request that was never answered.

The simulation (iverilog, a timing model of the chips) and the board runs are recorded outside this repository.
