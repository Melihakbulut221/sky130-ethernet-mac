"""Check that the testbench notices deliberately broken RTL. Each mutation must turn PASS into FAIL."""
import os
import subprocess
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MUT = [
    ("eth_util.v", "32'hEDB88320", "32'hEDB88321", "wrong CRC polynomial"),
    ("mac_tx.v", "cnt == 5'd23", "cnt == 5'd20", "inter-frame gap too short"),
    ("mac_tx.v", "(bcnt < 6'd59) ? S_PAD : S_FCS", "S_FCS", "no padding of short frames"),
    ("mac_rx.v", "(cnt < 11'd64)", "(cnt < 11'd20)", "runt frames not flagged"),
    ("mac_rx.v", "f_er | f_ovf", "f_ovf", "RX_ER ignored"),
    ("mac_rx.v", "promisc | uni_n | bc_n", "promisc | uni_n", "broadcast not accepted"),
    ("async_fifo.v", "{~wq2_rgray[AW:AW-1]", "{wq2_rgray[AW:AW-1]", "FIFO full flag broken"),
    ("mdio_master.v", "(start_rd ? 2'b10 : 2'b01)", "(start_rd ? 2'b01 : 2'b10)", "MDIO read and write opcodes swapped"),
]
SIM = "mkdir -p tb/out && iverilog -g2005 -o tb/out/sim_mut tb/tb_eth_mac.v tb/cells_stub.v rtl/*.v && vvp -n tb/out/sim_mut | grep RESULT"
bad = 0
for fn, a, b, what in MUT:
    p = os.path.join(ROOT, "rtl", fn)
    src = open(p).read()
    assert a in src, (fn, a)
    try:
        open(p, "w").write(src.replace(a, b, 1))
        out = subprocess.run([os.path.join(ROOT, "scripts", "vm.sh"), SIM], capture_output=True, text=True).stdout
    finally:
        open(p, "w").write(src)
    caught = "FAIL" in out
    bad += not caught
    print(flush=True, *[("caught  " if caught else "MISSED  ") + what + " :: " + out.strip().splitlines()[-1] if out.strip() else "no output: " + what])
print("mutations missed:", bad)
