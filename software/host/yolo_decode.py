"""Shared Tiny YOLOv2 region decoding and Darknet model helpers."""
from pathlib import Path
import struct

import cv2
import numpy as np

SOURCE = Path(__file__).resolve().parents[1] / 'models/tiny-yolov2'


def blocks():
    result = []
    for line in (SOURCE/'yolov2-tiny.cfg').read_text().splitlines():
        line = line.split('#')[0].strip()
        if line.startswith('['):
            result.append({'type':line[1:-1]})
        elif '=' in line:
            k,v=line.split('=',1); result[-1][k.strip()]=v.strip()
    return result


def cfg(items):
    return '\n'.join('['+b['type']+']\n'+'\n'.join(f'{k}={v}' for k,v in b.items() if k!='type') for b in items)+'\n'


def net_from_parts(parts, weights=None):
    config=np.frombuffer(cfg(parts).encode(),np.uint8)
    if weights is None:
        net=cv2.dnn.readNetFromDarknet(config)
    else:
        raw=struct.pack('<3iQ',0,2,0,0)+weights
        net=cv2.dnn.readNetFromDarknet(config,np.frombuffer(raw,np.uint8))
    net.setPreferableBackend(cv2.dnn.DNN_BACKEND_OPENCV)
    net.setPreferableTarget(cv2.dnn.DNN_TARGET_CPU)
    return net


def decoder(size):
    region=dict(blocks()[-1]); region['thresh']='0.25'
    net=net_from_parts([{'type':'net','batch':1,'channels':425,'width':size//32,'height':size//32},region])
    # DetectionModel disables internal Region NMS; reproduce that behavior.
    cv2.dnn_DetectionModel(net)
    return net


def detect(raw,image):
    h,w=image.shape[:2]; candidates={}
    for row in raw:
        c=int(np.argmax(row[5:])); score=float(row[5+c])
        if score<.25: continue
        cx,cy,bw,bh=[int(v) for v in row[:4]*np.array([w,h,w,h],np.float32)]
        x=max(0,min(cx-bw//2,w-1)); y=max(0,min(cy-bh//2,h-1))
        box=[x,y,max(1,min(bw,w-x)),max(1,min(bh,h-y))]
        candidates.setdefault(c,[]).append({'class':c,'confidence':score,'box':box})
    predictions=[]
    for c,items in sorted(candidates.items()):
        keep=cv2.dnn.NMSBoxes([p['box'] for p in items],[p['confidence'] for p in items],.25,.45)
        predictions += [items[int(i)] for i in np.asarray(keep).reshape(-1)]
    return predictions
