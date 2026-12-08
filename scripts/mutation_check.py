"""Check that the test bench notices deliberately broken RTL: each mutation must turn PASS
into FAIL. The mutants are simulated in parallel in one container run.

  python3 scripts/mutation_check.py [rtl-dir] [test-bench]     (default: rtl tb/tb_eth_mac.v)

Mutations whose pattern does not occur in the chosen RTL are left out (the list covers the
MAC with and without the version-3 features). MUT_ONLY="text|text" runs only the mutations
whose description contains one of the texts.
"""
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RTL = sys.argv[1] if len(sys.argv) > 1 else "rtl"
TB = sys.argv[2] if len(sys.argv) > 2 else "tb/tb_eth_mac.v"
MUT = [
    ("eth_util.v", "32'hEDB88320", "32'hEDB88321", "wrong CRC polynomial"),
    ("mac_tx.v", "(ifg == 4'd9)", "(ifg == 4'd7)", "inter-frame gap too short"),
    ("mac_tx.v", "(dcnt < 6'd59) ? S_PAD : S_FCS", "S_FCS", "no padding of short frames"),
    ("mac_tx.v", "if (cnt == 3'd6) state <= S_SFD", "if (cnt == 3'd5) state <= S_SFD", "preamble one byte short"),
    ("mac_tx.v", "tmr_idle  <= (pause_cnt == 16'd0) & (bo_cnt == 10'd0)", "tmr_idle  <= (bo_cnt == 10'd0)", "received pause time ignored"),
    ("mac_tx.v", "pq_val <= xoff ? 16'hFFFF : 16'h0000", "pq_val <= 16'hFFFF", "XON sent as XOFF"),
    ("mac_tx.v", "attempts == 5'd15", "attempts == 5'd17", "no limit of 16 attempts"),
    ("mac_tx.v", "late <= (txcnt >= 7'd66)", "late <= 1'b0", "late collision retried"),
    ("mac_tx.v", "(state == S_FCS) | (state == S_TAIL);", "(state == S_FCS);", "collision in the last bytes of a frame missed"),
    ("mac_tx.v", "    wire jam_pin   = half & (col_seen | col_live) & tail_last;", "    wire jam_pin   = 1'b0;", "no jam behind a collision in the last nibble"),
    ("mac_tx.v", "kind_now = collide ? K_RAW : K_IDLE; end", "kind_now = K_IDLE; end", "jam one byte late behind the last byte"),
    ("mac_tx.v", "cnt <= (state == S_TAIL) ? cnt + 3'd1 : 3'd0;", "cnt <= 3'd0;", "jam too long at the end of a frame"),
    ("mac_tx.v", "wire col_live  = col & ~(tail_last & phase);", "wire col_live  = col;", "jam behind an idle clock"),
    ("mac_tx.v", "late <= (txcnt >= 7'd66)", "late <= (txcnt >= 7'd60)", "slot time too short"),
    ("mac_tx.v", "late <= (txcnt >= 7'd66)", "late <= (txcnt >= 7'd72)", "slot time too long"),
    ("mac_tx.v", "attempts == 5'd15", "attempts == 5'd12", "gives up before the 16th attempt"),
    ("mac_tx.v", "if (p_bor) pause_cnt[15:8] <= pause_cnt[15:8] - 8'd1;", "", "pause timer does not borrow"),
    ("frame_buf.v", "frames <= frames + {8'd0, w_commit & ~w_abort} - {8'd0, release_ok};", "frames <= (frames + {8'd0, w_commit & ~w_abort} - {8'd0, release_ok}) & 9'h03F;", "frame counter wraps at 64"),
    ("ptp.v", "8'h6A: addend_w[23:16] <= wdata; 8'h6B: addend <= {wdata, addend_w};", "8'h6A: begin addend_w[23:16] <= wdata; addend[23:0] <= {wdata, addend_w[15:0]}; end 8'h6B: addend <= {wdata, addend_w};", "addend takes effect before its top byte"),
    ("mac_tx.v", "K_FCS:  crc <= {8'hFF, crc[31:8]};", "K_FCS:  crc <= crc;", "FCS bytes not shifted out"),
    ("mac_tx.v", "K_SFD:  crc <= 32'hFFFFFFFF;", "K_SFD:  crc <= 32'h0;", "CRC starts from zero"),
    # (removing "& ~(half & crs)" from go_data alone changes nothing the test can see: the gap
    #  counter is held at zero by the same condition)
    ("mac_tx.v", "if (state != S_IDLE || (half && crs)) ifg <= 4'd0", "if (state != S_IDLE) ifg <= 4'd0", "no gap after the carrier went away"),
    ("mac_tx.v", "bo_cnt <= lfsr[9:0] & bo_mask", "bo_cnt <= 10'd0", "no backoff after a collision"),
    ("mac_rx.v", "(cnt < 11'd64)", "(cnt < 11'd20)", "runt frames not flagged"),
    ("mac_rx.v", "if (d_er) er_seen <= 1'b1", "", "RX_ER ignored"),
    ("mac_rx.v", "promisc | m_uni | m_ex | m_bc", "promisc | m_uni | m_ex", "broadcast not accepted"),
    ("mac_rx.v", "h_idx  = ~crc_n[31:26]", "h_idx  = ~crc_n[30:25]", "wrong hash index"),
    ("mac_rx.v", "(ex_en[1] & m_x[1])", "(ex_en[1] & 1'b0)", "exact address 2 never matches"),
    ("mac_rx.v", "if (b != a_uni) m_uni <= 1'b0;", "if (b != a_uni && cnt != 11'd5) m_uni <= 1'b0;", "last byte of the station address not compared"),
    ("mac_rx.v", "if (cnt == 11'd0) mc_bit <= b[0];", "if (cnt == 11'd0) mc_bit <= b[1];", "wrong multicast bit"),
    ("mac_rx.v", "d_rxd <= rxd; d_dv <= rx_dv; d_er <= rx_er;", "d_rxd <= rxd; d_dv <= rx_dv; d_er <= 1'b0;", "RX_ER pin not connected"),
    ("mac_rx.v", "if (good && pause) begin", "if (pause) begin", "PAUSE frame with bad CRC obeyed"),
    ("mac_rx.v", "11'd17: pq[7:0]  <= b", "11'd17: pq[7:0]  <= 8'd0", "pause time low byte lost"),
    ("mac_rx.v", "if (pq_lo) pq[7:0]  <= b;", "if (pq_lo) pq[7:0]  <= 8'd0;", "pause time low byte lost"),
    ("mac_rx.v", "if (state == S_FIN1 && cnt[1:0] != 2'd0 && hv) cap = 1'b1;", "if (state == S_FIN1 && hv) cap = 1'b1;", "FCS word passed to the host"),
    ("mac_rx.v", "if (cnt == 11'd6) m_hash <= hash[h_q];", "if (cnt == 11'd5) m_hash <= hash[h_q];", "hash bit looked up one byte early"),
    ("mac_rx.v", "dribble <= nph", "dribble <= 1'b0", "alignment errors counted as CRC errors"),
    ("rx_path.v", "wire        bad     = st[11] | st[12]", "wire        bad     = st[12]", "frame with CRC error delivered"),
    ("rx_path.v", "& ~st[17] & ~st[18]", "& ~st[18]", "address filter verdict ignored"),
    ("rx_path.v", "else if (v && !eof && !fb_w_ready) drop <= 1'b1", "", "truncated frame delivered on overflow"),
    ("rx_path.v", "else if (level[9:1] >= {1'b0, wm_hi}) xoff <= 1'b1", "else if (1'b0) xoff <= 1'b1", "no PAUSE request at the high watermark"),
    ("tx_path.v", "(len == MAX_LEN)", "(len == 11'd2000)", "oversize transmit frame not dropped"),
    ("tx_path.v", "wire        r_rewind  = r_done & half & vd_v & (vd_rdata == VD_RETRY)", "wire        r_rewind  = 1'b0", "no retransmission after a collision"),
    ("frame_buf.v", "nxt = (a == LAST) ? BASE : a + 9'd1", "nxt = (a == LAST) ? LAST : a + 9'd1", "buffer pointers do not wrap"),
    ("frame_buf.v", "assign w_ready = (total < WORDS);", "assign w_ready = (total != WORDS);", "full buffer takes one more frame"),
    ("eth_regs.v", "if (cfg_rd && csel && !cfg_addr[0]) hi_shadow", "if (csel && !cfg_addr[0]) hi_shadow", "counter high byte latched without a read"),
    ("frame_buf.v", "assign r_nb    = r_last ? (r_hdr[1:0] - 2'd1) : 2'd3", "assign r_nb    = 2'd3", "length of the last word ignored"),
    ("frame_buf.v", "wire start = (rs == R_IDLE) & r_enable & (frames != 9'd0)", "wire start = (rs == R_IDLE) & r_enable", "reader starts on uncommitted frames"),
    ("eth_regs.v", "irq_stat        <= (irq_stat & ~cfg_wdata) | irq_set", "irq_stat        <= irq_stat | irq_set", "interrupt status can not be cleared"),
    ("eth_regs.v", "else if (ev[i] && cnt[16*i +: 16] != 16'hFFFF)", "else if (ev[0] && cnt[16*i +: 16] != 16'hFFFF)", "all counters count sent frames"),
    ("async_fifo.v", "{~wq2_rgray[AW:AW-1]", "{wq2_rgray[AW:AW-1]", "FIFO full flag broken"),
    ("async_fifo.v", "            end else if (rinc) rempty <= 1'b1;", "            end", "FIFO output register never empties"),
    ("eth_util.v", "else         {q_er, q_dv, q_rxd} <= a;", "else         {q_er, q_dv, q_rxd} <= {a[9:8], a[7:0] ^ 8'h01};", "receive pin stage corrupts a data bit"),
    ("mdio_master.v", "(start_rd ? 2'b10 : 2'b01)", "(start_rd ? 2'b01 : 2'b10)", "MDIO read and write opcodes swapped"),
    # ---- version 2 only
    ("mac_rx.v", "if (cnt == MAX_LEN) long <= 1'b1", "if (cnt == 11'd2000) long <= 1'b1", "long frames not flagged"),
    # ---- version 3: VLAN, queues, shaper, timestamps, checksums, low power idle, APB
    ("mac_rx.v", "if (cnt == (vlan ? MAX_LEN + 11'd4 : MAX_LEN)) long", "if (cnt == MAX_LEN + 11'd4) long", "untagged frames may be 1522 bytes long"),
    ("mac_rx.v", "if (cnt == (vlan ? MAX_LEN + 11'd4 : MAX_LEN)) long", "if (cnt == MAX_LEN) long", "tagged frames get no extra four bytes"),
    ("mac_rx.v", "vlan <= vl1 & (b == 8'h00)", "vlan <= 1'b0", "VLAN tag not recognised"),
    ("mac_rx.v", "state <= S_DATA; sfd_tgl <= ~sfd_tgl;", "state <= S_DATA;", "no receive timestamp trigger"),
    ("mac_rx.v", "lpi <= ~d_dv & d_er &", "lpi <= 1'b0 &", "received low power idle not seen"),
    ("mac_tx.v", "tx_er <= (q_kind == K_ERR) | (q_kind == K_LPI)", "tx_er <= (q_kind == K_ERR)", "low power idle not signalled", "S_LPI:"),
    ("mac_tx.v", "wake_done <= (wake_cnt[11:4] >= lpi_wake);", "wake_done <= 1'b1;", "wake time not kept"),
    ("mac_tx.v", "q_ts   <= ~src_pause & fifo_rdata[35];", "q_ts   <= ~src_pause;", "transmit timestamp without request"),
    ("eth_util.v", "assign f_re  = ~f_empty & ~v1;", "assign f_re  = ~f_empty;", "transmit word buffer takes words it has no room for"),
    ("eth_util.v", "if (pop)      q0 <= v1 ? q1 : f_rdata;", "if (pop)      q0 <= f_rdata;", "transmit word buffer skips its second word"),
    ("mac_rx.v", "fifo_wdata <= xw; fifo_we <= xwe;", "fifo_wdata <= xw; fifo_we <= xwe & ~xw[32];", "receive status word never written"),
    ("tx_path.v", "(left[10:3] == 8'd0) & (left[2:0] < nbytes)", "1'b0", "oversize transmit frame not dropped"),
    ("tx_path.v", "wire       a_rew  = a_done & half & vd_v & (vd_rdata == VD_RETRY)", "wire       a_rew  = 1'b0", "no retransmission after a collision"),
    ("tx_path.v", "act_q <= ready_q[1]", "act_q <= ready_q[1] & ~ready_q[0]", "normal queue served before the express queue"),
    ("tx_path.v", "(gate[0] & (need0 <= gate_rem))", "gate[0]", "shaper ignores the frame length"),
    ("tx_path.v", "{~qbv_en | (gate[1] & (need1 <= gate_rem)),", "{1'b1,", "express queue ignores its gate"),
    ("tx_path.v", "wire [15:0] ip_ck   = ~p_ipsum", "wire [15:0] ip_ck   = p_ipsum", "IP header checksum not complemented"),
    ("tx_path.v", "(ist == I_L4SUM && p_tcp) ? 4'b1100 : 4'b0011", "(ist == I_L4SUM && p_tcp) ? 4'b0011 : 4'b1100", "checksum written to the wrong bytes"),
    ("frame_parse.v", "(lo == 16'h0800) & (b2 == 8'h45)", "(lo == 16'h0800)", "IP header length not checked"),
    ("frame_parse.v", "frag   <= (lo[13:0] != 14'd0)", "frag   <= 1'b0", "fragments get a TCP/UDP check"),
    ("frame_parse.v", "vlan <= 1'b1; e <= 4'd3;", "vlan <= 1'b1;", "VLAN tag not skipped by the parser"),
    ("frame_parse.v", "udp_zero <= (lo == 16'd0)", "udp_zero <= 1'b0", "UDP without checksum reported as bad"),
    ("frame_parse.v", "wire [16:0] l4f = {1'b0, l4acc[15:0]} + {6'd0, l4acc[26:16]}", "wire [16:0] l4f = {1'b0, l4acc[15:0]}", "no end-around carry"),
    ("frame_parse.v", "(l4rem >= {13'd0, room}) ? room : l4rem[2:0]", "room", "padding summed into the checksum"),
    ("rx_path.v", "wire        ip_ok  = ip_chk & (p_ipsum == 16'hFFFF)", "wire        ip_ok  = ip_chk", "bad IP header checksum reported good"),
    ("rx_path.v", "commit & p_ptp & ~ptp_msg[3]", "commit & p_ptp", "general PTP messages time-stamped"),
    ("ptp.v", "wire rx_store = fin_ok & rx_keep & ~rx_valid", "wire rx_store = fin_ok & rx_keep", "receive timestamp overwritten"),
    ("ptp.v", "sec <= sec + 32'd1; ns <= ns_n[29:0] - BILLION", "ns <= ns_n[29:0] - BILLION", "seconds do not count"),
    ("ptp.v", "{1'b0, addend[31:24]} + {8'd0, sub_n[24]}", "{1'b0, addend[31:24]}", "sub-nanosecond carry lost"),
    ("ptp.v", "if (tx_store) begin tx_ts <= tx_c;", "if (tx_store) begin tx_ts <= {sec, ns};", "transmit timestamp taken at the end of the frame"),
    ("qbv.v", "list[26*idx +: 2] : 2'b11", "list[1:0] : 2'b11", "gate list stuck at its first entry"),
    ("qbv.v", "assign enable  = ctrl[0] & run", "assign enable  = 1'b0", "shaper never active"),
    ("eth_regs.v", "{lpi_rx ^ lpi_rx_d, ev_ts}", "{1'b0, ev_ts}", "LPI change interrupt missing"),
    ("eth_regs.v", "irq2_stat <= irq2_stat | irq2_set; lpi_rx_d", "lpi_rx_d", "timestamp interrupt missing"),
    ("frame_buf.v", "{1'b0, head} + 10'd1 + {1'b0, w_patch_idx}", "{1'b0, head} + {1'b0, w_patch_idx}", "checksum patched into the wrong word"),
    ("frame_buf.v", "assign s0_wmask = w_patch ? w_patch_mask : 4'hF", "assign s0_wmask = 4'hF", "patch overwrites the whole word"),
    ("frame_buf.v", "r_incr ? ({9'd0, start} + {9'd0, fetch})", "r_incr ? ({9'd0, fetch})", "header word never freed"),
    # (an APB write that is also taken in the setup phase, "cfg_we = psel & pwrite", is not in
    #  the list: address and data are the same in both phases, so every register write of the
    #  test bench just happens twice with the same value)
]

# a fifth entry is text that must occur in the file as well (the line to break is there, but
# dead, in the version without that feature)
MUT = [m[:4] for m in MUT if os.path.exists(os.path.join(ROOT, RTL, m[0]))
       and all(t in open(os.path.join(ROOT, RTL, m[0])).read() for t in (m[1],) + tuple(m[4:]))]
if os.environ.get("MUT_ONLY"):     # only the mutations whose description contains one of these texts
    MUT = [m for m in MUT if any(t in m[3] for t in os.environ["MUT_ONLY"].split("|"))]
work = os.path.join(ROOT, "tb", "out", "mut")
shutil.rmtree(work, ignore_errors=True)
for k, (fn, a, b, what) in enumerate(MUT):
    d = os.path.join(work, "m%02d" % k)
    shutil.copytree(os.path.join(ROOT, RTL), d)
    p = os.path.join(d, fn)
    src = open(p).read()
    open(p, "w").write(src.replace(a, b, 1))

open(os.path.join(work, "run.sh"), "w").write("""#!/bin/sh
# run inside the container from the project root: all mutants, eight at a time
SRAM=$(ls /pdk/ciel/sky130/versions/*/sky130A/libs.ref/sky130_sram_macros/verilog/sky130_sram_2kbyte_1rw1r_32x512_8.v | head -1)
python3 scripts/sram_model.py "$SRAM" tb/out/sram_model.v
one() {
    iverilog -g2005 -o $1/sim %s tb/cells_stub.v $1/*.v tb/out/sram_model.v > $1/log 2>&1 \
        && vvp -n $1/sim >> $1/log 2>&1
    grep RESULT $1/log | tail -1 > $1/result
}
n=0
for d in tb/out/mut/m*; do
    one $d &
    n=$((n + 1))
    if [ $((n %% 8)) -eq 0 ]; then wait; fi
done
wait
for d in tb/out/mut/m*; do echo "$d $(cat $d/result)"; done
""" % TB)
out = subprocess.run([os.path.join(ROOT, "scripts", "vm.sh"), "sh tb/out/mut/run.sh"],
                     capture_output=True, text=True).stdout
res = {}
for line in out.splitlines():
    if line.startswith("tb/out/mut/m"):
        d, _, r = line.partition(" ")
        res[int(d.rsplit("m", 1)[1])] = r.strip()
bad = 0
for k, (fn, a, b, what) in enumerate(MUT):
    r = res.get(k, "")
    caught = "FAIL" in r
    bad += not caught
    print(("caught  " if caught else "MISSED  ") + what + " :: " + (r or "no result"))
print("mutations: %d, missed: %d" % (len(MUT), bad))
shutil.rmtree(work, ignore_errors=True)
