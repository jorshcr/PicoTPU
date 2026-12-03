"""Check coverage and summarize a completed XSim network log."""
import re
import sys
from pathlib import Path
layers=[(416,3,16,3),(208,16,32,3),(104,32,64,3),(52,64,128,3),
        (26,128,256,3),(13,256,512,3),(13,512,1024,3),(13,1024,512,3),(13,512,425,1)]
log=Path(sys.argv[1]).read_text()
records=[dict((k,int(v)) for k,v in re.findall(r'(\w+)=(\d+)',line))
         for line in log.splitlines() if line.startswith('NET layer=')]
assert len(records)==9
summary=re.search(r'PASS whole network reads=(\d+) writes=(\d+) refreshes=(\d+)',log)
assert summary
reads=writes=0
print('|Conv|Input read/wait|Weights|Pool/write/wait|Compute + other|Total ms|')
print('|---:|---:|---:|---:|---:|---:|')
tot=[0]*5
for i,((w,c,f,k),rec) in enumerate(zip(layers,records),1):
    groups=(f+7)//8
    assert rec['rows']==w*c*groups and rec['tiles']==w*((w+7)//8)*groups
    reads+=w*c*groups*((w+15)//16)+groups*((8*c*k*k+15)//16)
    ow=w//2 if i<=5 else w
    run=4 if i<=5 else 8
    writes+=ow*((ow+run-1)//run)*f
    values=[rec['input'],rec['weight'],rec['output'],rec['clocks']-rec['input']-rec['weight']-rec['output'],rec['clocks']]
    tot=[a+b for a,b in zip(tot,values)]
    print('|'+str(i)+'|'+''.join(f'{v/1e5:.2f}|' for v in values))
assert reads==int(summary[1]) and writes==int(summary[2]),(reads,writes,summary.groups())
print('|Total|'+''.join(f'{v/1e5:.2f}|' for v in tot))
print('Checked command counts:',reads,'reads,',writes,'masked writes.')
