"""PC side of the USB-UART link to UartDdrBridge (hardware/rtl/UartDdrBridge.sv).

Frame to the FPGA: 0xA5, cmd, addr (3 bytes LE, 8-byte-word address), count (2 bytes LE,
words), payload (WRITE only, count x 8 bytes LE), checksum = sum of bytes after 0xA5 mod 256.
Response: 0x5A, cmd, code (0x06 ACK / 0x15 NAK), extra, data, checksum (same rule).
  PING ACK extra: b'YOLO' + version byte. STATUS ACK extra: status byte.
  NAK extra: reason (1 checksum, 2 bad count, 3 unknown command); a NAKed WRITE wrote nothing.
  READ ACK: count x 8 data bytes. WRITE count 1..512, READ count 1..65535.
One frame at a time: send, then wait for its response. A frame with no response (lost
bytes, timed out on the FPGA after ~200 ms) is retried.

Usage (3 Mbaud default; --loopback-sim uses BridgeModel instead of a serial port):
  fpga_link.py --port /dev/ttyUSB1 ping | status | start [--mode N]
  fpga_link.py --port COM5 memtest --mbytes 16
  fpga_link.py --port COM5 upload models/tiny-yolov2-int8/model_256.bin
  fpga_link.py --port COM5 image some.jpg
  fpga_link.py --port COM5 output out.npy
"""
import argparse
import json
import sys
import time
import zlib
from pathlib import Path

import numpy as np

SOFTWARE = Path(__file__).resolve().parents[1]
LAYOUT = SOFTWARE / 'golden/layers_256.json'

SYNC_TX, SYNC_RX = 0xA5, 0x5A
PING, WRITE, READ, START, STATUS = 0x01, 0x02, 0x03, 0x04, 0x05
ACK, NAK = 0x06, 0x15
NAK_REASONS = {1: 'checksum', 2: 'bad count', 3: 'unknown command'}
MAX_WRITE_WORDS, MAX_READ_WORDS = 512, 65535
PING_ID, PING_VERSION = b'YOLO', 1
DEFAULT_BAUD = 3_000_000
TURNAROUND_S = 0.001    # USB round trip per frame with the FTDI latency timer at 1 ms


class LinkError(Exception):
    """A frame failed after all retries, or a response was malformed."""


class NakError(LinkError):
    """The bridge answered NAK; reason is the NAK reason byte."""

    def __init__(self, cmd, reason):
        super().__init__(f'cmd {cmd:#04x} NAK: {NAK_REASONS.get(reason, reason)}')
        self.reason = reason


def encode_frame(cmd, addr=0, count=0, payload=b''):
    """Frame bytes for one command. addr in 8-byte words, count in words."""
    body = bytes([cmd]) + addr.to_bytes(3, 'little') + count.to_bytes(2, 'little') + payload
    return bytes([SYNC_TX]) + body + bytes([sum(body) & 0xFF])


def read_exact(link, n):
    """Read n bytes or raise LinkError on timeout."""
    data = link.read(n)
    if len(data) != n:
        raise LinkError(f'timeout: got {len(data)} of {n} bytes')
    return data


def read_response(link, cmd, n_extra=0, n_words=0):
    """Read one response; returns (extra bytes, data bytes). Raises NakError on NAK."""
    head = read_exact(link, 3)
    if head[0] != SYNC_RX or head[1] != cmd:
        raise LinkError(f'bad response header {head.hex()} for cmd {cmd:#04x}')
    if head[2] == NAK:
        rest = read_exact(link, 2)
        if (head[1] + head[2] + rest[0]) & 0xFF != rest[1]:
            raise LinkError('bad NAK checksum')
        raise NakError(cmd, rest[0])
    if head[2] != ACK:
        raise LinkError(f'bad response code {head[2]:#04x}')
    rest = read_exact(link, n_extra + 8 * n_words + 1)
    if (head[1] + head[2] + sum(rest[:-1])) & 0xFF != rest[-1]:
        raise LinkError(f'bad response checksum for cmd {cmd:#04x}')
    return rest[:n_extra], rest[n_extra:-1]


def transact(link, cmd, addr=0, count=0, payload=b'', n_extra=0, n_words=0, retries=3):
    """Send a frame and read its response, retrying on timeouts and checksum NAKs."""
    frame = encode_frame(cmd, addr, count, payload)
    for attempt in range(retries + 1):
        link.write(frame)
        try:
            return read_response(link, cmd, n_extra, n_words)
        except NakError as e:
            if e.reason != 1 or attempt == retries:
                raise
        except LinkError:
            if attempt == retries:
                raise
        link.reset_input_buffer()
    raise LinkError('unreachable')


def ping(link):
    """Returns (id bytes, version). Raises LinkError if the ID is not b'YOLO'."""
    extra, _ = transact(link, PING, n_extra=5)
    if extra[:4] != PING_ID:
        raise LinkError(f'unexpected PING id {extra[:4]!r}')
    return extra[:4], extra[4]


def status(link):
    """Status byte from the system (uart_test_top: bit 0 = MIG calibration done; system_top:
    see decode_status)."""
    extra, _ = transact(link, STATUS, n_extra=1)
    return extra[0]


SYSTEM_STATES = ['INIT', 'WAIT_MODEL', 'READY', 'START_CAPTURE', 'WAIT_CAPTURE', 'START_PREP',
                 'WAIT_PREP', 'CAPTURED', 'START_RUN', 'WAIT_RUN', 'DONE']
CAPTURE_ERROR_STEP = 15


def decode_status(byte):
    """system_top STATUS byte (hardware/rtl/SystemController.sv): [3:0] state code, or the
    error step while the error bit is set (15 = capture error), [4] last run done without
    error, [5] error, [6] model loaded, [7] a prepared frame is waiting to run."""
    error = bool(byte & 0x20)
    code = byte & 0x0F
    return {'state': 'READY' if error else (SYSTEM_STATES[code] if code < len(SYSTEM_STATES) else code),
            'done': bool(byte & 0x10), 'error': error, 'error_step': code if error else None,
            'model_loaded': bool(byte & 0x40), 'frame_ready': bool(byte & 0x80)}


def start(link, mode=0):
    """Pulse the bridge's start output; mode goes in the address field (SystemController:
    1 MODEL_LOADED, 2 CAPTURE, 3 RUN, 4 CAPTURE_RUN; ignored by the test designs)."""
    transact(link, START, addr=mode)


def write_block(link, addr, data):
    """Write data (bytes, multiple of 8, at most 4096) at word address addr."""
    if len(data) % 8 or not 0 < len(data) <= 8 * MAX_WRITE_WORDS:
        raise ValueError('write_block takes 8 to 4096 bytes in whole words')
    transact(link, WRITE, addr, len(data) // 8, data)


def read_block(link, addr, count):
    """Read count words (any number) from word address addr; returns bytes."""
    out = bytearray()
    while count > 0:
        n = min(count, MAX_READ_WORDS)
        _, data = transact(link, READ, addr, n, n_words=n)
        out += data
        addr, count = addr + n, count - n
    return bytes(out)


def expected_upload_seconds(nbytes, baud=DEFAULT_BAUD, verify=True):
    """Wire time plus per-frame turnaround for an upload of nbytes in 512-word frames."""
    frames = -(-nbytes // (8 * MAX_WRITE_WORDS))
    wire = nbytes + frames * (8 + 4)                    # WRITE frames (8 + payload), ACKs (4)
    if verify:
        wire += nbytes + frames * (8 + 4)               # READ frames (8), data responses (4 + data)
    turns = frames * (2 if verify else 1)
    return wire * 10 / baud + turns * TURNAROUND_S


def write_bytes(link, base_addr, data, verify=True, progress=True, label='upload'):
    """Write data at base_addr in 512-word frames; with verify, read each block back and
    compare CRC32, rewriting a block once on mismatch. Returns elapsed seconds."""
    data = bytes(data) + bytes(-len(data) % 8)
    step = 8 * MAX_WRITE_WORDS
    t0 = time.monotonic()
    shown = -1
    for off in range(0, len(data), step):
        block = data[off:off + step]
        addr = base_addr + off // 8
        for attempt in range(2):
            write_block(link, addr, block)
            if not verify or zlib.crc32(read_block(link, addr, len(block) // 8)) == zlib.crc32(block):
                break
            if attempt == 1:
                raise LinkError(f'{label}: read-back mismatch at word {addr:#x}')
        pct = 100 * (off + len(block)) // len(data)
        if progress and pct // 5 != shown:
            shown = pct // 5
            rate = (off + len(block)) / max(time.monotonic() - t0, 1e-9) / 1024
            print(f'\r{label}: {pct:3d}%  {rate:7.1f} KB/s', end='', flush=True)
    if progress:
        print()
    return time.monotonic() - t0


def upload_file(link, path, base_addr, verify=True, baud=DEFAULT_BAUD):
    """Upload a file to word address base_addr with per-block read-back verification."""
    data = Path(path).read_bytes()
    expect = expected_upload_seconds(len(data), baud, verify)
    print(f'{path}: {len(data)} bytes to word {base_addr:#x}, expected {expect:.1f} s '
          f'at {baud} baud ({"with" if verify else "without"} read-back)')
    took = write_bytes(link, base_addr, data, verify, label=Path(path).name)
    print(f'measured {took:.1f} s ({len(data) / took / 1024:.1f} KB/s of file data)')
    return took


def load_layout():
    """Memory map and layer table from export_ddr.py."""
    return json.loads(LAYOUT.read_text())


def write_image(link, image_path, layout=None):
    """Prepare an image with int_ref.preprocess and write it to the input feature map."""
    import cv2
    sys.path.insert(0, str(SOFTWARE / 'golden'))
    import int_ref
    layout = layout or load_layout()
    x = int_ref.preprocess(cv2.imread(str(image_path)))
    words = int_ref.pack_fmap(x)
    write_bytes(link, layout['input']['base'], words.astype('<u8').tobytes(), label='image')
    return x


def read_output(link, layout=None):
    """Read the final OUTPUT region; returns int8 [H, W, C] (8 x 8 x 425)."""
    sys.path.insert(0, str(SOFTWARE / 'golden'))
    import int_ref
    layout = layout or load_layout()
    o = layout['output']
    words = -(-o['W'] // 8) * o['H'] * o['C']
    raw = np.frombuffer(read_block(link, o['base'], words), dtype='<u8')
    return int_ref.unpack_fmap(raw, o['H'], o['W'], o['C'])


def memtest(link, mbytes, base_addr=0, seed=1):
    """Write mbytes of random data from base_addr, read it all back, compare."""
    data = np.random.default_rng(seed).integers(0, 256, mbytes << 20, dtype=np.uint8).tobytes()
    t_write = write_bytes(link, base_addr, data, verify=False, label='memtest write')
    t0 = time.monotonic()
    back = read_block(link, base_addr, len(data) // 8)
    t_read = time.monotonic() - t0
    bad = sum(a != b for a, b in zip(np.frombuffer(back, np.uint64), np.frombuffer(data, np.uint64)))
    print(f'memtest {mbytes} MB: write {t_write:.1f} s, read {t_read:.1f} s, '
          f'{bad} mismatched words')
    return bad


class BridgeModel:
    """Python model of UartDdrBridge behind a serial-port interface (write, read,
    reset_input_buffer), for testing without hardware. wire_seconds accumulates the time
    the bytes would take on the UART. corrupt_next / drop_next inject faults."""

    def __init__(self, mem_words=1 << 24, status_byte=0x01, baud=DEFAULT_BAUD):
        self.mem = bytearray(8 * mem_words)
        self.status_byte = status_byte
        self.baud = baud
        self.inbuf = bytearray()
        self.outbuf = bytearray()
        self.start_pulses = 0
        self.start_modes = []
        self.frames = 0
        self.wire_seconds = 0.0
        self.corrupt_next = False
        self.drop_next = False

    def on_start(self, mode):
        """Hook for system models: called after the ACK of a START with its mode byte."""

    def write(self, data):
        data = bytearray(data)
        self.wire_seconds += len(data) * 10 / self.baud
        if self.corrupt_next and len(data) > 1:
            data[-1] ^= 0x01
            self.corrupt_next = False
        self.inbuf += data
        self._parse()
        return len(data)

    def read(self, n):
        out = bytes(self.outbuf[:n])
        del self.outbuf[:n]
        self.wire_seconds += len(out) * 10 / self.baud
        return out

    def reset_input_buffer(self):
        self.outbuf.clear()

    def _respond(self, cmd, code, extra=b''):
        body = bytes([cmd, code]) + extra
        if self.drop_next:
            self.drop_next = False
            return
        self.outbuf += bytes([SYNC_RX]) + body + bytes([sum(body) & 0xFF])

    def _parse(self):
        while True:
            i = self.inbuf.find(SYNC_TX)
            if i < 0:
                self.inbuf.clear()
                return
            del self.inbuf[:i]
            if len(self.inbuf) < 7:
                return
            cmd = self.inbuf[1]
            addr = int.from_bytes(self.inbuf[2:5], 'little')
            count = int.from_bytes(self.inbuf[5:7], 'little')
            plen = 8 * count if cmd == WRITE else 0
            if len(self.inbuf) < 8 + plen:
                return
            body = bytes(self.inbuf[1:7 + plen])
            checksum = self.inbuf[7 + plen]
            del self.inbuf[:8 + plen]
            self.frames += 1
            self._execute(cmd, addr, count, body[6:], sum(body) & 0xFF == checksum)

    def _execute(self, cmd, addr, count, payload, sum_ok):
        count_ok = {WRITE: 0 < count <= MAX_WRITE_WORDS, READ: count > 0}.get(cmd, True)
        if not sum_ok:
            return self._respond(cmd, NAK, bytes([1]))
        if not PING <= cmd <= STATUS:
            return self._respond(cmd, NAK, bytes([3]))
        if not count_ok:
            return self._respond(cmd, NAK, bytes([2]))
        if cmd == PING:
            self._respond(cmd, ACK, PING_ID + bytes([PING_VERSION]))
        elif cmd == STATUS:
            self._respond(cmd, ACK, bytes([self.status_byte]))
        elif cmd == START:
            self.start_pulses += 1
            self.start_modes.append(addr & 0xFF)
            self._respond(cmd, ACK)
            self.on_start(addr & 0xFF)
        elif cmd == WRITE:
            self.mem[8 * addr:8 * addr + len(payload)] = payload
            self._respond(cmd, ACK)
        else:
            self._respond(cmd, ACK, bytes(self.mem[8 * addr:8 * (addr + count)]))


def open_link(args):
    """Serial port (pyserial) or the loopback model."""
    if args.loopback_sim:
        return BridgeModel(baud=args.baud)
    import serial
    return serial.Serial(args.port, args.baud, timeout=2)


def main():
    """Command line front end."""
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    p.add_argument('--port')
    p.add_argument('--baud', type=int, default=DEFAULT_BAUD)
    p.add_argument('--loopback-sim', action='store_true', help='talk to BridgeModel, no hardware')
    sub = p.add_subparsers(dest='cmd', required=True)
    sub.add_parser('ping')
    sub.add_parser('status')
    st = sub.add_parser('start')
    st.add_argument('--mode', type=int, default=0, help='system_top: 1 model loaded, 2 capture, 3 run, 4 both')
    m = sub.add_parser('memtest')
    m.add_argument('--mbytes', type=int, default=16)
    u = sub.add_parser('upload')
    u.add_argument('path')
    u.add_argument('--base', type=lambda s: int(s, 0), help='word address (default: model base)')
    u.add_argument('--no-verify', action='store_true')
    im = sub.add_parser('image')
    im.add_argument('path')
    o = sub.add_parser('output')
    o.add_argument('npy')
    args = p.parse_args()
    if not args.loopback_sim and not args.port:
        p.error('--port is required without --loopback-sim')
    link = open_link(args)
    if args.cmd == 'ping':
        ident, version = ping(link)
        print(f'PING ok: {ident.decode()} version {version}')
    elif args.cmd == 'status':
        s = status(link)
        print(f'STATUS {s:#04x} {decode_status(s)}')
    elif args.cmd == 'start':
        start(link, args.mode)
        print(f'START sent (mode {args.mode})')
    elif args.cmd == 'memtest':
        sys.exit(1 if memtest(link, args.mbytes) else 0)
    elif args.cmd == 'upload':
        base = args.base if args.base is not None else load_layout()['model_bin']['base_word']
        upload_file(link, args.path, base, verify=not args.no_verify, baud=args.baud)
    elif args.cmd == 'image':
        write_image(link, args.path)
        print('image written to the input feature map')
    else:
        out = read_output(link)
        np.save(args.npy, out)
        print(f'output {out.shape} saved to {args.npy}')


if __name__ == '__main__':
    main()
