"""Compare all nine completed layer schedules against the archived rough run."""
from pathlib import Path
import re

here = Path(__file__).resolve().parent
def records(path,tag):
    text=path.read_text()
    assert 'PASS whole network' in text, path
    found=[dict((k,int(v)) for k,v in re.findall(r'(\w+)=(\d+)',s))
           for s in text.splitlines() if s.startswith(tag+' ')]
    assert [r['layer'] for r in found]==list(range(1,10)),path
    return found
baseline=here.parent/'ddr-network/network-rough.log'
batch=here/'network_ddr_tb.log'
before,after=records(baseline,'NET'),records(batch,'NET')
deadline=records(batch,'DEADLINE')
def counts(path):
    return tuple(map(int,re.search(r'PASS whole network reads=(\d+) writes=(\d+)',path.read_text()).groups()))
groups=sum((f+7)//8 for f in (16,32,64,128,256,512,1024,512,425))
r,w=counts(baseline)
assert counts(batch)==(r+2*groups,w)
def ms(clocks):return clocks/100000
def total(rows,key):return sum(ms(row[key]) for row in rows)
def other(row):return ms(row['clocks']-row['input']-row['weight']-row['output'])
lines=['# Nine-layer XSim latency with strided row batches','',
       '416×416 Tiny YOLOv2, 100 MHz engine, same rough DDR2 timing, serialized load/compute/write schedule. C and its five-cycle postprocessing completion model, pooling service, 64-bit row sink and masked writer follow the baseline. B is the pre-prefetch snapshot from cf58a7f. The current transfer engine additionally loads eight INT32 biases per filter group. Synthetic timing benchmark, not a detector accuracy test or board measurement.','',
       '| Layer | Before ms | Batched ms | Input wait ms | Weights + biases ms | Pool/write ms | Compute + control ms |',
       '|---:|---:|---:|---:|---:|---:|---:|']
for a,b in zip(before,after):
    assert (a['tiles'],a['rows'])==(b['tiles'],b['rows'])
    lines.append(f"| {a['layer']} | {ms(a['clocks']):.2f} | {ms(b['clocks']):.2f} | {ms(b['input']):.2f} | {ms(b['weight']):.2f} | {ms(b['output']):.2f} | {other(b):.2f} |")
lines.append('| **Total** | '+' | '.join(f'{x:.2f}' for x in (total(before,'clocks'),total(after,'clocks'),total(after,'input'),total(after,'weight'),total(after,'output'),sum(map(other,after))))+' |')
lines+=['',f"Input wait fell from {total(before,'input'):.2f} ms to {total(after,'input'):.2f} ms. Reads/writes: {counts(batch)}; the additional {groups*2} reads match the bias blocks exactly. Each batch issues the same spatial row for all channels at the padded plane stride. The bench checks every accepted batch address, every row boundary count and every layer’s output count.",'',
        '## Look-ahead timing budget (optimization 2 was disabled)','',
        'Worst measured one-row batch refills versus available FEED clocks if prefetch starts at the first tile of an output row. All columns are 100 MHz engine clocks. Comparison excludes potential contention with writeback, any fourth-slot allocation delay, and arbitration overhead. A full first-tile FEED is a useful earlier comparison point, not the correctness deadline.','',
        '| Layer | Worst refill | First tile FEED | All horizontal tiles FEED | Row FEED minus refill |',
        '|---:|---:|---:|---:|---:|']
for d in deadline:
    lines.append(f"| {d['layer']} | {d['max_refill']} | {d['single_tile_feed']} | {d['row_feed']} | {d['row_feed']-d['max_refill']} |")
lines+=['','If the next row is late, C finishes the current tile normally. B stalls in WAIT_TILE_ROWS only when the next tile needs a nonresident window. To measure exposed wait in an overlapped run, count from that boundary to the committed-row handshake.','',
        '[Batched log](network_ddr_tb.log) · [Original log](../ddr-network/network-rough.log) · [Testbench](network_ddr_tb.sv) · [Reproduce](run.ps1)']
report='\n'.join(lines)+'\n'
(here/'latency.md').write_text(report,encoding='utf-8')
print(report)
