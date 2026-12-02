"""Tests for fpga_link.py against its BridgeModel (no hardware). Run: python test_fpga_link.py
Exits 1 on the first failure; prints PASS lines otherwise."""
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
import fpga_link as fl

HERE = Path(__file__).resolve().parent
MODEL_BIN = fl.SOFTWARE / 'models/tiny-yolov2-int8/model_256.bin'


def test_commands():
    """PING, STATUS, START answers match the RTL bridge's constants."""
    link = fl.BridgeModel(mem_words=1 << 20, status_byte=0xA3)
    assert fl.ping(link) == (b'YOLO', 1)
    assert fl.status(link) == 0xA3
    fl.start(link)
    assert link.start_pulses == 1
    assert fl.encode_frame(fl.PING) == bytes([0xA5, 1, 0, 0, 0, 0, 0, 1])
    print('PASS commands: ping, status, start, frame encoding')


def test_blocks():
    """Random-size writes and reads at odd addresses, including the 512-word maximum."""
    rng = np.random.default_rng(3)
    link = fl.BridgeModel(mem_words=1 << 20)
    ref = rng.integers(0, 256, 8 * 20000, dtype=np.uint8).tobytes()
    base, done = 0x12345, 0
    while done < 20000:
        n = min(int(rng.integers(1, 513)), 20000 - done)
        fl.write_block(link, base + done, ref[8 * done:8 * (done + n)])
        done += n
    assert fl.read_block(link, base, 20000) == ref
    assert fl.read_block(link, base + 7, 70000)[:8 * 19993] == ref[56:]
    print('PASS blocks: 20000 words in random-size frames, reads up to 70000 words')


def test_naks_and_retries():
    """Bad checksum NAK writes nothing; bad counts and commands NAK; faults are retried."""
    link = fl.BridgeModel(mem_words=1 << 16)
    frame = bytearray(fl.encode_frame(fl.WRITE, 10, 1, b'\x11' * 8))
    frame[-1] ^= 1
    link.write(frame)
    try:
        fl.read_response(link, fl.WRITE)
        raise AssertionError('no NAK')
    except fl.NakError as e:
        assert e.reason == 1
    assert link.mem[80:88] == bytes(8)
    for cmd, count, reason in [(fl.WRITE, 513, 2), (fl.READ, 0, 2), (0x7E, 0, 3)]:
        payload = bytes(8 * count) if cmd == fl.WRITE else b''
        try:
            fl.transact(link, cmd, 0, count, payload)
            raise AssertionError('no NAK')
        except fl.NakError as e:
            assert e.reason == reason
    link.corrupt_next = True
    fl.write_block(link, 10, b'\x22' * 8)
    link.drop_next = True
    assert fl.read_block(link, 10, 1) == b'\x22' * 8
    print('PASS naks: checksum NAK writes nothing, count/command NAKs, corrupted and lost frames retried')


def test_upload_and_output():
    """upload_file with read-back verification; image and output round trip."""
    link = fl.BridgeModel()
    with tempfile.TemporaryDirectory() as d:
        path = Path(d) / 'blob.bin'
        data = np.random.default_rng(5).integers(0, 256, 300_001, dtype=np.uint8).tobytes()
        path.write_bytes(data)
        fl.upload_file(link, path, 0x54000)
        assert bytes(link.mem[8 * 0x54000:8 * 0x54000 + len(data)]) == data
    layout = fl.load_layout()
    o = layout['output']
    out = np.random.default_rng(6).integers(-128, 128, (o['H'], o['W'], o['C'])).astype(np.int8)
    sys.path.insert(0, str(fl.SOFTWARE / 'golden'))
    import int_ref
    packed = int_ref.pack_fmap(out).astype('<u8').tobytes()
    link.mem[8 * o['base']:8 * o['base'] + len(packed)] = packed
    assert np.array_equal(fl.read_output(link), out)
    print('PASS upload: 300001-byte file verified per block; output region read as 8x8x425')


def test_model_upload_time():
    """Upload model_256.bin through the model; the model's wire time matches the estimate."""
    if not MODEL_BIN.exists():
        print('SKIP model upload: model_256.bin not generated')
        return
    link = fl.BridgeModel()
    fl.upload_file(link, MODEL_BIN, fl.load_layout()['model_bin']['base_word'])
    size = MODEL_BIN.stat().st_size
    expect = fl.expected_upload_seconds(size)
    wire = link.wire_seconds
    turn = expect - wire
    print(f'model_256.bin {size} bytes: expected {expect:.1f} s = wire {wire:.1f} s (model) '
          f'+ {turn:.1f} s turnaround')
    assert abs(expect - fl.TURNAROUND_S * 2 * -(-size // 4096) - wire) < 0.01
    print('PASS model upload: verified and wire time matches the estimate')


def test_show_frame():
    """show_frame reads FRAME and the input map, saves both PNGs, and checks frame_prep."""
    import cv2
    import show_frame
    sys.path.insert(0, str(fl.SOFTWARE / 'golden'))
    import int_ref
    link = fl.BridgeModel()
    layout = fl.load_layout()
    frame = np.random.default_rng(7).integers(0, 1 << 16, (480, 640)).astype(np.uint16)
    fb, ib = layout['regions']['FRAME']['base'], layout['input']['base']
    packed = int_ref.pack_frame(frame).astype('<u8').tobytes()
    link.mem[8 * fb:8 * fb + len(packed)] = packed
    prepped = int_ref.pack_fmap(int_ref.frame_prep(frame)).astype('<u8').tobytes()
    link.mem[8 * ib:8 * ib + len(prepped)] = prepped
    with tempfile.TemporaryDirectory() as d:
        assert show_frame.show(link, d)
        assert cv2.imread(str(Path(d) / 'frame.png')).shape == (480, 640, 3)
        assert cv2.imread(str(Path(d) / 'prepped.png')).shape == (256, 256, 3)
        link.mem[8 * ib + 100] ^= 1
        assert not show_frame.show(link, d)
    print('PASS show_frame: frame and input map read back, PNGs saved, frame_prep match and mismatch detected')


def test_cli():
    """The command line runs against --loopback-sim."""
    for args in (['ping'], ['status'], ['start'], ['memtest', '--mbytes', '1']):
        r = subprocess.run([sys.executable, str(HERE / 'fpga_link.py'), '--loopback-sim', *args],
                           capture_output=True, text=True)
        assert r.returncode == 0, r.stderr
    print('PASS cli: ping, status, start, memtest with --loopback-sim')


if __name__ == '__main__':
    for test in (test_commands, test_blocks, test_naks_and_retries, test_upload_and_output,
                 test_model_upload_time, test_show_frame, test_cli):
        test()
    print('PASS: fpga_link loopback-sim tests')
