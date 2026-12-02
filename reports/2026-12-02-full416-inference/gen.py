import sys,cv2,numpy as np
from pathlib import Path
import int_ref as ref
root=Path(sys.argv[1]); net=ref.load_quantized(root/'software/models/tiny-yolov2-int8',416)
pic=sorted((root/'software/models/coco-val2017-fixed100/images').glob('*.jpg'))[0]
x=ref.preprocess(cv2.imread(str(pic)),416); print(pic.name,flush=True)
def planar(t):
 h,w,c=t.shape
 return np.pad(t.transpose(2,0,1),((0,0),(0,0),(0,(-w)%16))).tobytes()
def put(f,addr,data):
 data+=bytes((-len(data))%16); f.write('@%x\n'%(addr//16))
 f.writelines(data[i:i+16][::-1].hex()+'\n' for i in range(0,len(data),16))
a,b=0x1000000,0x1400000; wt,bi=0x2000000,0x1900000
with open('ddr.hex','w') as mem,open('table.mem','w') as tbl,open('check.txt','w') as chk:
 put(mem,a,planar(x))
 for i,s in enumerate(net):
  h,w,ci=x.shape; pool=s['type']=='pool'; act=shift=stride=k=0; co=ci
  if pool:
   stride=s['stride']; y=ref.maxpool(x,stride)
  else:
   weights=s['w']; co,_,k,_=weights.shape; shift=s['shift']; act=int(s['act']); assert 0<=shift<=15
   raw=ref.pack_weights(weights).reshape((co+7)//8,-1).astype('<u8')
   packed=b''.join(v.tobytes()+bytes((-v.nbytes)%16) for v in raw)
   biases=ref.pack_bias(s['b']).astype('<u8').tobytes()
   put(mem,wt,packed);put(mem,bi,biases)
   y=ref.conv_layer(x,weights,s['b'],shift,act)
  v=int(pool)<<144|h<<135|w<<126|ci<<115|co<<104|int(k==3)<<103|shift<<99|act<<98|stride<<96|(a//8)<<72|(b//8)<<48|(wt//8)<<24|bi//8
  tbl.write(f'{v:040x}\n'); logical=y.transpose(2,0,1).copy();logical.tofile(f'step{i}.bin'); hh,ww,cc=y.shape;chk.write(f'{b} {hh} {ww} {cc}\n')
  print(i,y.shape,flush=True)
  if not pool: wt+=len(packed);bi+=len(biases)
  x=y;a,b=b,a
