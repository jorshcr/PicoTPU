"""Generate a packed 8x16 DDR image and a bit-exact reference for all 15 steps."""
import os
from pathlib import Path
import sys

import cv2


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "software/golden"))
os.environ["PICOTPU_ARRAY"] = "8x16"
import int_ref
from planar import pack_filter_group_data, pack_planar, table_row


def write_beats(stream, address, data):
    assert address % 16 == 0
    data += bytes(-len(data) % 16)
    stream.write(f"@{address // 16:x}\n")
    for offset in range(0, len(data), 16):
        stream.write(data[offset:offset + 16][::-1].hex() + "\n")


def generate(root, size):
    net = int_ref.load_quantized(root / "software/models/tiny-yolov2-int8", 416)
    image = root / "software/models/coco-val2017-fixed100/images/000000005529.jpg"
    if not image.is_file():
        raise FileNotFoundError(f"Place the fixed COCO val2017 fixture at {image}")
    activation = int_ref.preprocess(cv2.imread(str(image)), size)
    # Use the same disjoint test regions as the saved 8x8 experiment.
    src, dst = 0x1000000, 0x1400000
    weight_addr, bias_addr = 0x2000000, 0x1900000
    with open("ddr.hex", "w") as mem, open("table.mem", "w") as table, open("check.txt", "w") as checks:
        write_beats(mem, src, pack_planar(activation))
        for step, layer in enumerate(net):
            h, w, cin = activation.shape
            pool = layer["type"] == "pool"
            row = dict(pool=int(pool), h=h, w=w, cin=cin, cout=cin, ks=1, shift=0,
                       act=0, stride=0, wt=weight_addr, bi=bias_addr)
            row.update({"in": src, "out": dst})
            if pool:
                row["stride"] = layer["stride"]
                activation = int_ref.maxpool(activation, layer["stride"])
            else:
                weights, biases = pack_filter_group_data(layer["w"], layer["b"])
                write_beats(mem, weight_addr, weights)
                write_beats(mem, bias_addr, biases)
                row.update(cout=layer["w"].shape[0], ks=layer["w"].shape[2],
                           shift=layer["shift"], act=int(layer["act"]))
                activation = int_ref.conv_layer(activation, layer["w"], layer["b"], layer["shift"], layer["act"])
                weight_addr += len(weights)
                bias_addr += len(biases)
            table.write(f"{table_row(row):040x}\n")
            activation.transpose(2, 0, 1).tofile(f"step{step}.bin")
            h, w, channels = activation.shape
            checks.write(f"{dst} {h} {w} {channels}\n")
            src, dst = dst, src


if __name__ == "__main__":
    size = int(sys.argv[2]) if len(sys.argv) > 2 else 416
    if size not in (32, 416):
        raise ValueError("Use 416 for full resolution or 32 for the quick regression")
    generate(Path(sys.argv[1]), size)
