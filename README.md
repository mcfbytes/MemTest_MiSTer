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

The DE25-Nano build (`memtest_DE25`) tests the board's own SDRAM (128 MB in two chips) at one fixed
setting, the one the PSX core uses on this board: 101.605 MHz, CAS latency 2, the SDRAM clock at
180 degrees. A pass here means the memory holds the PSX core's timing. The cycle is 9.85 ns and the
chip is rated for this latency down to 10 ns.

* The screen is the same. The frequency field shows the measured clock (about 101 MHz) and the size field 3.
* Up, Down and auto mode do nothing: the clock is fixed. Enter, A or Start resets the test.
* C (gamepad B) switches between both chips (size field 3), chip 1 (2) and chip 2 (1).
* The test is passed if the failed counter stays at 0 while the passed counter climbs. Each pass covers
  all 128 MB. Let it run 10 minutes for a quick check, 1-2 hours to be sure, with the board at the
  temperature it reaches in use.
* A failure means this board's SDRAM cannot hold that timing, so the PSX core cannot be trusted on it.
* The clock comes from a PLL of the framework's own on pin BF23 (`de25/core_up`), as the PSX core's does on the
  framework's route A. A video mode change or a pixel-clock trim does not reach it.

The build and the framework are described in `de25/README.md`.
