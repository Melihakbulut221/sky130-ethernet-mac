"""Build the stimulus and expected-response files for tb_eth_mac.v.

The frame check sequence comes from zlib.crc32, so the hardware CRC is checked
against an independent implementation.

word formats (16 bit hex)
  tx_in   01bb byte | 02bb last byte | 05nn pause nn*16 clk cycles | f000 end
  tx_exp  100n nibble | 2000 end of frame | 4000 aborted frame (TX_ER) | f000 end
  rx_in   100n nibble | 300n nibble with RX_ER | 20nn nn idle nibbles |
          40nn host stall on/off | 50vv write control register | f000 end
  rx_exp  10bb byte | 20bb last byte, good | 30bb last byte, error |
          4000 errored frame, content not compared | f000 end
"""
import os
import random
import struct
import zlib

random.seed(2026)
HERE = os.path.dirname(os.path.abspath(__file__))
VEC = os.path.join(HERE, "vec")
MAC = bytes([0x02, 0x12, 0x34, 0x56, 0x78, 0x9A])
OTHER = bytes([0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE])
BCAST = b"\xff" * 6
MCAST = bytes([0x01, 0x00, 0x5E, 0x00, 0x00, 0xFB])


def fcs(data):
    return struct.pack("<I", zlib.crc32(data) & 0xFFFFFFFF)


def nibbles(data):
    out = []
    for b in data:
        out += [b & 15, b >> 4]
    return out


def rnd(n):
    return bytes(random.randrange(256) for _ in range(n))


# ----------------------------------------------------------------- transmit
tx_in, tx_exp = [], []


def tx_frame(data, pause_at=None):
    for i, b in enumerate(data):
        if pause_at is not None and i == pause_at:
            tx_in.append(0x0500 | 40)
        tx_in.append((0x0200 if i == len(data) - 1 else 0x0100) | b)
    if pause_at is not None:
        tx_exp.append(0x4000)
        return
    padded = data + b"\x00" * max(0, 60 - len(data))
    wire = [5] * 15 + [0xD] + nibbles(padded + fcs(padded))
    tx_exp.extend(0x1000 | n for n in wire)
    tx_exp.append(0x2000)


for n in (60, 1, 20, 59, 61, 64, 1514, 100, 333, 46):
    tx_frame(MAC + OTHER + rnd(n - 12) if n >= 14 else rnd(n))
tx_frame(rnd(200), pause_at=100)          # host stalls in mid frame -> underrun
for n in (60, 75, 1500):
    tx_frame(rnd(n))

# ------------------------------------------------------------------ receive
rx_in, rx_exp = [], []
n_ok = n_err = 0


def rx_wire(nibs, er_at=None, pre=15, gap=24):
    for _ in range(pre):
        rx_in.append(0x1005)
    rx_in.append(0x100D)
    for i, n in enumerate(nibs):
        rx_in.append((0x3000 if i == er_at else 0x1000) | n)
    rx_in.append(0x2000 | gap)


def rx_frame(dst, n, expect="good", bad_crc=False, er_at=None, extra_nibble=False, pre=15, gap=24):
    """n = frame length on the wire including the FCS."""
    global n_ok, n_err
    body = dst + OTHER + rnd(n - 16) if n >= 16 else rnd(max(n - 4, 0))
    f = bytearray(fcs(body))
    if bad_crc:
        f[1] ^= 0x10
    nibs = nibbles(body + bytes(f))
    if extra_nibble:
        nibs.append(0x7)
    rx_wire(nibs, er_at=er_at, pre=pre, gap=gap)
    if expect == "drop":
        return
    if expect == "any":
        rx_exp.append(0x4000)
        n_err += 1
        return
    for b in body[:-1]:
        rx_exp.append(0x1000 | b)
    if expect == "good":
        rx_exp.append(0x2000 | body[-1]); n_ok += 1
    else:
        rx_exp.append(0x3000 | body[-1]); n_err += 1


rx_in.append(0x2000 | 40)
rx_frame(MAC, 64)
rx_frame(MAC, 65)
rx_frame(MAC, 1518)
rx_frame(OTHER, 64, expect="drop")
rx_frame(BCAST, 64)
rx_frame(MCAST, 64, expect="drop")
rx_frame(MAC, 100, expect="err", bad_crc=True)
rx_frame(MAC, 30, expect="err")                      # runt with a valid FCS
rx_frame(MAC, 200, expect="err", er_at=150)          # PHY flags a symbol error
rx_frame(MAC, 80, expect="err", extra_nibble=True)   # odd number of nibbles
rx_frame(MAC, 72, pre=5)                             # shortened preamble
rx_frame(MAC, 3, expect="drop")                      # fragment, shorter than an address
rx_frame(MAC, 1522)
rx_frame(MAC, 1523, expect="any")                    # one byte over the limit
rx_frame(MAC, 1700, expect="any")
for _ in range(6):
    rx_frame(MAC, random.randrange(64, 400))
rx_in.append(0x4001)                                 # host stops reading: FIFO overflows
rx_frame(MAC, 120, expect="any", gap=60)
rx_in.append(0x4000)
rx_in.append(0x2000 | 80)
rx_frame(MAC, 90)                                    # must recover
rx_in.append(0x5000 | 0b1110)                        # accept multicast
rx_in.append(0x2000 | 40)
rx_frame(MCAST, 64)
rx_frame(OTHER, 64, expect="drop")
rx_in.append(0x5000 | 0b1101)                        # promiscuous
rx_in.append(0x2000 | 40)
rx_frame(OTHER, 64)
rx_frame(MAC, 64)
rx_in.append(0x2000 | 100)

tx_in.append(0xF000); tx_exp.append(0xF000); rx_in.append(0xF000); rx_exp.append(0xF000)
os.makedirs(VEC, exist_ok=True)
for name, words in (("tx_in", tx_in), ("tx_exp", tx_exp), ("rx_in", rx_in), ("rx_exp", rx_exp),
                    ("counts", [n_ok & 255, n_err & 255])):
    with open(os.path.join(VEC, name + ".hex"), "w") as fh:
        fh.write("\n".join("%04x" % w for w in words) + "\n")
    print(name, len(words))
print("expected good", n_ok, "bad", n_err)
