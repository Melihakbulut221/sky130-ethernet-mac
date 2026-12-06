"""Assign every placed standard cell to an RTL block.

Reads release/eth_mac_top.nl.v and release/eth_mac_top.def (run from the repo root).
Cells whose output net keeps a hierarchical name (u_tx.*, u_rxfifo.*, ...) are seeds; the rest
take the label of the cells they drive, then of the cells that drive them. Cell widths come
from the gap to the next cell in the row, so no LEF is needed. Writes layout_blocks.json.
"""
import re, json, collections
nl=open('release/eth_mac_top.nl.v').read()
cells={}
for m in re.finditer(r'^ (sky130_fd_sc_hd__\w+) (\S+) \((.*?)\);', nl, re.S|re.M):
    typ,name,body=m.groups()
    pins=dict((p,n.strip()) for p,n in re.findall(r'\.(\w+)\(([^)]*)\)', body))
    cells[name.lstrip('\\')]=(typ,pins)
OUT={'X','Y','Q','Q_N','COUT','SUM','HI','LO'}
def grp(net):
    n=net.lstrip('\\').strip()
    if n.startswith('u_txfifo.') or n.startswith('txf_'): return 'txfifo'
    if n.startswith('u_rxfifo.') or n.startswith('rxf_'): return 'rxfifo'
    if n.startswith('u_tx.') or n.startswith('u_s_txen') or n.startswith('u_rs_tx') or n in('tx_en_s','rst_tx_n'): return 'tx'
    if n.startswith('u_rx.') or re.match(r'u_s_(rxen|prom|multi)|u_rs_rx',n) or n in('rx_en_s','promisc_s','multi_s','rst_rx_n','ok_tgl','err_tgl'): return 'rx'
    if n.startswith('u_mdio.') or n.startswith('md_'): return 'mdio'
    if re.match(r'mac_addr|ctrl|cnt_|cfg_|u_t_|u_rs_sys|rst_s_n',n): return 'host'
    if n.startswith('clknet'): return 'clk'
    return None
drv={}; load=collections.defaultdict(list)
for c,(t,p) in cells.items():
    for pin,net in p.items():
        if pin in OUT: drv[net]=c
        elif pin not in('VPWR','VGND','VPB','VNB'): load[net].append(c)
lab={}
for c,(t,p) in cells.items():
    if c.startswith('clkbuf') or c.startswith('clkload'): lab[c]='clk'; continue
    for pin,net in p.items():
        if pin in OUT:
            g=grp(net)
            if g and g!='clk': lab[c]=g
print('seed',len(lab),'of',len(cells))
skip={n for n,l in load.items() if len(l)>40}
for it in range(60):
    new={}
    for c,(t,p) in cells.items():
        if c in lab: continue
        f=collections.Counter(); b=collections.Counter()
        for pin,net in p.items():
            if pin in('VPWR','VGND','VPB','VNB') or net in skip: continue
            if pin in OUT:
                for l in load[net]:
                    if lab.get(l) not in(None,'clk'): f[lab[l]]+=1
            else:
                d=drv.get(net)
                if d and lab.get(d) not in(None,'clk'): b[lab[d]]+=1
                g=grp(net)
                if g and g!='clk': b[g]+=1
        if f: new[c]=f.most_common(1)[0][0]
        elif b and it>2: new[c]=b.most_common(1)[0][0]
    if not new: break
    lab.update(new)
print('labelled',len(lab), collections.Counter(lab.values()))
un=[c for c in cells if c not in lab]; print('unlabelled',len(un),un[:20])
# DEF
d=open('release/eth_mac_top.def').read()
comp=d[d.index('COMPONENTS'):d.index('END COMPONENTS')]
rows=collections.defaultdict(list)
for m in re.finditer(r'- (\S+) (\S+) .*?(?:PLACED|FIXED) \( (\d+) (\d+) \)', comp):
    rows[int(m.group(4))].append((int(m.group(3)),m.group(1).replace('\\',''),m.group(2)))
out=[]
for y,r in rows.items():
    r.sort()
    for i,(x,n,t) in enumerate(r):
        w=(r[i+1][0]-x) if i+1<len(r) else 460*3
        if n.startswith(('FILLER','TAP','PHY')): continue
        out.append((x/1000,y/1000,w/1000,n,t,lab.get(n,'other')))
print(len(out), collections.Counter(o[5] for o in out))
pins=re.findall(r'- (\S+) \+ NET \S+ \+ DIRECTION (\w+).*?PLACED \( (-?\d+) (-?\d+) \)', d[d.index('\nPINS'):d.index('END PINS')], re.S)
json.dump({'cells':out,'pins':[(n.replace('\\',''),dr,int(x)/1000,int(y)/1000) for n,dr,x,y in pins]},open('layout_blocks.json','w'))
side=collections.defaultdict(list)
for n,dr,x,y in pins:
    x=int(x);y=int(y)
    s='L' if x<2000 else 'R' if x>305000 else 'B' if y<2000 else 'T'
    side[s].append(re.sub(r'\[\d+\]','',n.replace('\\','')))
for s,v in side.items(): print(s, collections.Counter(v))
