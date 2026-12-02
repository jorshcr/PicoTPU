"""Tests for fpga_link.py (PicoTPU_Top protocol) against its BridgeModel (no hardware). Run: python test_fpga_link.py
Exits 1 on the first failure; prints PASS lines otherwise."""
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
import fpga_link as fl

HERE = Path(__file__).resolve().parent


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


def test_status():
    """STATUS decoding follows peripherals.sv's status_in; DDR ownership is enforced."""
    s = fl.decode_status(0xC0)
    assert s['size'] == 416 and s['model_request'] and not s['model_ready']
    assert s['phase'] == 'model upload'
    s = fl.decode_status(0x38)
    assert s['size'] == 256 and s['frame_armed'] and s['configured'] and s['model_ready']
    assert fl.decode_status(0xA4)['phase'] == 'frame captured, press to run'
    assert fl.decode_status(0xA2)['phase'] == 'results ready'
    assert 'camera_error' in fl.describe(0xB9)
    link = fl.BridgeModel(mem_words=1 << 16, status_byte=0xB8)
    try:
        fl.read_output(link, 416)
        raise AssertionError('read outside the export window must be refused')
    except fl.LinkError as e:
        assert 'not accepting' in str(e)
    print('PASS status: STATUS bits (size, model_request/ready, armed flags, export, camera_error), '
          'reads refused unless the PC owns DDR')


def test_upload_and_output():
    """Model image upload (two segments, read-back verified) then START; output and frame read
    back in the planar layout of both sizes."""
    rng = np.random.default_rng(5)
    with tempfile.TemporaryDirectory() as d:
        path = Path(d) / 'model.bin'
        segs = [(fl.planar.WEIGHT_BASE, rng.integers(0, 256, 300_000, dtype=np.uint8).tobytes()),
                (fl.planar.BIAS_BASE, rng.integers(0, 256, 4_096, dtype=np.uint8).tobytes())]
        fl.planar.write_model(path, 416, segs)
        link = fl.BridgeModel(status_byte=0xD0)
        link.on_start = lambda: setattr(link, 'status_byte', 0xB8)
        fl.upload_model(link, path)
        assert link.start_pulses == 1 and fl.decode_status(link.status_byte)['model_ready']
        for addr, data in segs:
            assert bytes(link.mem[addr:addr + len(data)]) == data
        link = fl.BridgeModel(status_byte=0x50)
        try:
            fl.upload_model(link, path)
            raise AssertionError('a 416 model must be refused by a 256 bitstream')
        except fl.LinkError as e:
            assert 'bitstream is 256' in str(e)
    for size, status_byte, grid in ((416, 0xB2, 13), (256, 0x32, 8)):
        link = fl.BridgeModel(status_byte=status_byte)
        o = fl.planar.output_region(fl.board_rows(size))
        assert (o['H'], o['W'], o['C']) == (grid, grid, 425)
        out = rng.integers(-128, 128, (grid, grid, 425)).astype(np.int8)
        packed = fl.planar.pack_planar(out)
        link.mem[o['base']:o['base'] + len(packed)] = packed
        assert np.array_equal(fl.read_output(link, size), out)
        frame = rng.integers(0, 1 << 16, (size, size)).astype(np.uint16)
        raw = fl.int_ref.pack_frame(frame).astype('<u8').tobytes()
        link.mem[:len(raw)] = raw
        assert np.array_equal(fl.read_frame(link, size), frame)
    print('PASS upload: model image segments verified per block, START commits; '
          'planar output 13x13x425 / 8x8x425 and raw frame read back')


def test_model_upload_time():
    """Upload the real model image through the model; wire time matches the estimate."""
    path = fl.SOFTWARE / 'models/tiny-yolov2-int8/model_planar_416.bin'
    if not path.exists():
        print('SKIP model upload: run software/golden/planar.py first')
        return
    link = fl.BridgeModel(status_byte=0xD0)
    took = fl.upload_model(link, path, commit=False)
    size = sum(len(d) for _, d in fl.planar.read_model(path)[1])
    expect = fl.expected_upload_seconds(size)
    frames = sum(-(-len(d) // 4096) for _, d in fl.planar.read_model(path)[1])
    wire = link.wire_seconds
    print(f'model_planar_416.bin {size} bytes of model: expected {expect:.1f} s = wire '
          f'{wire:.1f} s (model) + turnaround; loopback took {took:.1f} s')
    assert abs(expect - fl.TURNAROUND_S * 2 * frames - wire) < 0.02
    print('PASS model upload: verified and wire time matches the estimate')


def test_cli():
    """The command line runs against --loopback-sim."""
    for args in (['ping'], ['status'], ['start'], ['memtest', '--mbytes', '1']):
        r = subprocess.run([sys.executable, str(HERE / 'fpga_link.py'), '--loopback-sim', *args],
                           capture_output=True, text=True)
        assert r.returncode == 0, r.stderr
    print('PASS cli: ping, status, start, memtest with --loopback-sim')


if __name__ == '__main__':
    for test in (test_commands, test_blocks, test_naks_and_retries, test_status,
                 test_upload_and_output, test_model_upload_time, test_cli):
        test()
    print('PASS: fpga_link loopback-sim tests')
