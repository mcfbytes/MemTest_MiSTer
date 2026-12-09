#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ddrlat bench (tb/ddrlat_tb.sv): Verilator lint of the bench core, then the Icarus run. From the repository root.
#   DDRLAT_TB_OUT  output directory (default build/ddrlat_tb); the two display frames are written there as PPM.
# Icarus 12 and Verilator 5; without them here, the run moves into the r513-vl:local container.
set -u
if [ -z "${DDRLAT_TB_INNER:-}" ] && ! { iverilog -V 2>/dev/null | grep -q 'version 1[2-9]' && command -v verilator >/dev/null; }; then
	exec docker run --rm -u "$(id -u):$(id -g)" -e DDRLAT_TB_OUT -e DDRLAT_TB_INNER=1 -v "$PWD:/w" -w /w r513-vl:local \
		sh tb/ddrlat.sh "$@"
fi
O=${DDRLAT_TB_OUT:-build/ddrlat_tb}
mkdir -p "$O"
verilator --lint-only -Wall -Wno-WIDTH -Wno-BLKSEQ -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM --top-module ddrlat rtl/ddrlat.sv || exit 1
verilator --lint-only -Wall -Wno-WIDTH -Wno-DECLFILENAME --top-module ddrlat_vid rtl/ddrlat_vid.sv || exit 1
echo "ddrlat lint: PASS"
iverilog -g2012 -o "$O/ddrlat_tb.vvp" rtl/ddrlat.sv rtl/ddrlat_vid.sv tb/ddrlat_tb.sv || exit 1
vvp -n "$O/ddrlat_tb.vvp" | tee "$O/ddrlat_tb.log"
grep -q 'ddrlat_tb: .* 0 failed: PASS' "$O/ddrlat_tb.log"
