"""Draw the block-coloured layout from layout_blocks.json (see layout_blocks_map.py).

Writes layout_blocks.html (one SVG, 1920 x 1270). Pass --labels to print block names on the
layout. Turn it into a PNG with any headless Chromium, for example:
  chrome --headless --force-device-scale-factor=1.5 --window-size=1920,1270 \\
         --screenshot=docs/img/layout_blocks.png layout_blocks.html
"""
import json, collections, sys
D=json.load(open('layout_blocks.json'))
W,H=307.31,318.03
S=3.0; OX,OY=250,205   # chip origin on canvas
COL={'txfifo':'#338ced','tx':'#00a888','rxfifo':'#e76624','rx':'#d28e05','mdio':'#e24d8b','host':'#9887ef','clk':'#8a8f98'}
NAME={'txfifo':'TX FIFO','tx':'MAC transmit','rxfifo':'RX FIFO','rx':'MAC receive','mdio':'MDIO master','host':'Host registers','clk':'Clock trees'}
DESC={'txfifo':'16 × 9-bit flip-flop buffer. Carries bytes from the 50 MHz host clock to the 25 MHz transmit clock (Gray-coded pointers).',
'tx':'Builds the frame: preamble, start delimiter, padding to 60 bytes, CRC-32, 96-bit gap. Sends 4-bit nibbles to the PHY.',
'rx':'Finds the start delimiter, joins nibbles into bytes, filters the address, checks CRC-32, strips the checksum with a 5-byte delay line.',
'rxfifo':'16 × 10-bit flip-flop buffer. Carries received bytes from the 25 MHz receive clock back to the host clock.',
'mdio':'Shifts 64-bit management frames to the PHY registers, divides the host clock down to MDC, holds read and write data.',
'host':'MAC address (48 bits), control bits, good and bad frame counters, register read-back, reset and pulse synchronizers.',
'clk':'Buffers that deliver the three clocks (host, MII TX, MII RX) to 775 flip-flops with low skew.'}
order=['txfifo','tx','rx','rxfifo','mdio','host','clk']
cnt=collections.Counter(); ff=collections.Counter(); cen=collections.defaultdict(lambda:[0,0,0])
rects=[]
for x,y,w,n,t,g in D['cells']:
    cnt[g]+=1
    if '__df' in t: ff[g]+=1
    a=w*2.72; c=cen[g]; c[0]+= (x+w/2)*a; c[1]+=(y+1.36)*a; c[2]+=a
    px=OX+x*S; py=OY+(H-y-2.72)*S
    rects.append(f'<rect x="{px:.1f}" y="{py:.1f}" width="{w*S-0.4:.1f}" height="{2.72*S-0.9:.1f}" fill="{COL[g]}"/>')
print({g:(cnt[g],ff[g],round(c[0]/c[2]),round(c[1]/c[2])) for g,c in cen.items()}, file=sys.stderr)
cw,ch=W*S,H*S
o=[]
o.append(f'''<!doctype html><html><head><meta charset="utf-8"><style>
html,body{{margin:0;background:#0d1117}} svg{{display:block}}
text{{font-family:-apple-system,"Helvetica Neue",Helvetica,Arial,sans-serif;fill:#e6edf3}}
.t{{font-size:44px;font-weight:700}} .s{{font-size:22px;fill:#9aa4b2}}
.pin{{font-size:19px;fill:#c9d1d9;font-weight:600}} .pin2{{font-size:16px;fill:#8b949e}}
.ln{{font-size:25px;font-weight:700}} .ld{{font-size:18.5px;fill:#b6bfca}} .lc{{font-size:17px;fill:#8b949e}}
.lab{{font-size:24px;font-weight:700;paint-order:stroke;stroke:#0d1117;stroke-width:7px;stroke-linejoin:round}}
</style></head><body><svg xmlns="http://www.w3.org/2000/svg" width="1920" height="1270" viewBox="0 0 1920 1270">''')
o.append('<text x="60" y="68" class="t">What sits where on the Ethernet MAC layout</text>')
o.append('<text x="60" y="104" class="s">Placed and routed on SKY130, 307 × 318 µm. Every rectangle is one standard cell, coloured by the block it belongs to. Filler and tap cells are not drawn.</text>')
o.append(f'<rect x="{OX-6}" y="{OY-6}" width="{cw+12:.0f}" height="{ch+12:.0f}" fill="#161b22" stroke="#3d444d" stroke-width="2"/>')
o+=rects
# pin side annotations
def side(x,y,anchor,l1,l2,rot=None):
    tr=f' transform="rotate({rot} {x} {y})"' if rot else ''
    o.append(f'<g{tr}><text x="{x}" y="{y}" text-anchor="{anchor}" class="pin">{l1}</text><text x="{x}" y="{y+22}" text-anchor="{anchor}" class="pin2">{l2}</text></g>')
side(OX-44,OY+ch/2,'middle','HOST SIDE · transmit bytes in','tx_data[7:0], valid/last/ready, clk, reset, cfg_addr',-90)
side(OX+cw/2,OY-40,'middle','HOST SIDE · register bus','cfg_wdata[7:0], cfg_rdata[7:0]')
side(OX+cw/2,OY+ch+32,'middle','HOST SIDE · received bytes out','rx_data[7:0], valid/last/err/ready')
side(OX+cw+58,OY+ch/2,'middle','PHY SIDE · MII and MDIO','mii_txd[3:0], mii_rxd[3:0], tx/rx clocks, mdc, mdio',90)
# pin ticks
for n,dr,x,y in D['pins']:
    px=OX+x*S; py=OY+(H-y)*S
    o.append(f'<circle cx="{px:.1f}" cy="{py:.1f}" r="3.2" fill="#e6edf3"/>')
LAB_PLACEHOLDER='@@LABELS@@'
o.append(LAB_PLACEHOLDER)
# legend
lx=OX+cw+120; ly=230
def wrap(s,n):
    out=[];cur=''
    for w in s.split():
        if len(cur)+len(w)+1>n: out.append(cur);cur=w
        else: cur=(cur+' '+w).strip()
    out.append(cur); return out
for g in order:
    o.append(f'<rect x="{lx}" y="{ly-20}" width="22" height="22" rx="4" fill="{COL[g]}"/>')
    o.append(f'<text x="{lx+36}" y="{ly}" class="ln">{NAME[g]}</text>')
    extra=f'{cnt[g]:,} cells' + (f' · {ff[g]} flip-flops' if ff[g] else '')
    o.append(f'<text x="{lx+36+len(NAME[g])*14.5+18}" y="{ly}" class="lc">{extra}</text>')
    yy=ly+27
    for l in wrap(DESC[g],62):
        o.append(f'<text x="{lx+36}" y="{yy}" class="ld">{l}</text>'); yy+=24
    ly=yy+24
o.append(f'<text x="{lx}" y="{ly+4}" class="ln">How data moves</text>')
o.append(f'<text x="{lx}" y="{ly+32}" class="ld">Transmit, left to right: host → TX FIFO → MAC transmit → PHY.</text>')
o.append(f'<text x="{lx}" y="{ly+56}" class="ld">Receive, right to bottom: PHY → MAC receive → RX FIFO → host.</text>')
o.append(f'<text x="{lx}" y="{ly+80}" class="ld">The placer pulled each block toward the pins it talks to.</text>')
ly+=120
o.append(f'<text x="{lx}" y="{ly+6}" class="lc">Cell counts include the hold and drive buffers added during place and route.</text>')
o.append(f'<text x="{lx}" y="{ly+30}" class="lc">Block of each cell traced from the final netlist; not fabricated.</text>')
o.append('</svg></body></html>')
labs=[]
for g in order:
    if g=='clk': continue
    c=cen[g]; x=OX+c[0]/c[2]*S; y=OY+(H-c[1]/c[2])*S
    labs.append(f'<text x="{x:.0f}" y="{y:.0f}" text-anchor="middle" class="lab">{NAME[g]}</text>')
open('layout_blocks.html','w').write('\n'.join(o).replace(LAB_PLACEHOLDER,'\n'.join(labs) if '--labels' in sys.argv else ''))
