"""PC side of the USB-UART link to the PicoTPU_Top board design (hardware/rtl/UartDdrBridge.sv,
reached through peripherals.sv and system_controller.sv).

Frame to the FPGA: 0xA5, cmd, addr (3 bytes LE, 8-byte-word address), count (2 bytes LE,
words), payload (WRITE only, count x 8 bytes LE), checksum = sum of bytes after 0xA5 mod 256.
Response: 0x5A, cmd, code (0x06 ACK / 0x15 NAK), extra, data, checksum (same rule).
  PING ACK extra: b'YOLO' + version byte. STATUS ACK extra: status byte (decode_status).
  NAK extra: reason (1 checksum, 2 bad count, 3 unknown command); a NAKed WRITE wrote nothing.
  READ ACK: count x 8 data bytes. WRITE count 1..512, READ count 1..65535.
  START: no arguments. It closes the PC's DDR session: after the model upload (model_commit)
  or after reading the results (export_commit).
One frame at a time: send, then wait for its response. A frame with no response (lost
bytes, timed out on the FPGA after ~200 ms) is retried.

DDR ownership: the bridge reaches DDR only while STATUS shows model_request (before the
model is committed) or export_active (results ready, until START). A READ or WRITE at any
other time waits inside the bridge until the PC owns DDR again, so check_owner() is called
before every READ and WRITE these tools send.

Usage (3 Mbaud default; --loopback-sim uses BridgeModel instead of a serial port):
  fpga_link.py --port /dev/ttyUSB1 ping | status | start
  fpga_link.py --port COM5 memtest --mbytes 16          (before the model is uploaded)
  fpga_link.py --port COM5 upload models/tiny-yolov2-int8/model_planar_416.bin [--no-commit]
  fpga_link.py --port COM5 output out.npy [--frame frame.npy]   (while export_active)
"""
import argparse
import sys
import time
import zlib
from pathlib import Path

import numpy as np

SOFTWARE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SOFTWARE / 'golden'))
import int_ref                                      # noqa: E402
import planar                                       # noqa: E402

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
    """STATUS byte (see decode_status)."""
    extra, _ = transact(link, STATUS, n_extra=1)
    return extra[0]


# peripherals.sv: status_in = {FRAME_SIZE==416, model_request, model_ready, configured,
#                              frame_armed, infer_armed, export_active, camera_error}
STATUS_BITS = ['camera_error', 'export_active', 'infer_armed', 'frame_armed', 'configured',
               'model_ready', 'model_request', 'size_416']


def decode_status(byte):
    """PicoTPU_Top STATUS byte -> dict of its flags plus 'phase' and 'size'.
    [0] camera_error  Ov7670Capture's error flag (overflow or short frame)
    [1] export_active results ready; the PC owns DDR until it sends START
    [2] infer_armed   a frame was captured; the next button press runs the network
    [3] frame_armed   idle; the next button press captures a frame
    [4] configured    the camera's SCCB register table has been written
    [5] model_ready   the model upload was committed
    [6] model_request waiting for the model; the PC owns DDR until it sends START
    [7] size_416      the bitstream was built with FRAME_SIZE 416 (else 256)"""
    s = {name: bool(byte >> i & 1) for i, name in enumerate(STATUS_BITS)}
    s['size'] = 416 if s['size_416'] else 256
    s['phase'] = ('model upload' if s['model_request'] else 'results ready' if s['export_active']
                  else 'frame captured, press to run' if s['infer_armed']
                  else 'idle, press to capture' if s['frame_armed']
                  else 'capturing or running' if s['model_ready'] else 'calibrating')
    return s


def describe(byte):
    """STATUS byte as one line of text."""
    s = decode_status(byte)
    flags = [n for n in ('configured', 'model_ready', 'camera_error') if s[n]]
    return f'STATUS {byte:#04x}: {s["phase"]} ({s["size"]}; {", ".join(flags) or "no flags"})'


def check_owner(link):
    """Raise LinkError unless the PC owns DDR now (model_request or export_active)."""
    byte = status(link)
    s = decode_status(byte)
    if not (s['model_request'] or s['export_active']):
        raise LinkError(f'the board is not accepting DDR reads or writes now: {describe(byte)}')
    return s


def wait_status(link, test, timeout_s, poll_s=0.005, on_poll=None):
    """Poll STATUS until test(decoded) is true; returns (byte, decoded) or raises LinkError."""
    t0 = time.monotonic()
    while True:
        if on_poll is not None:
            on_poll()
        byte = status(link)
        s = decode_status(byte)
        if test(s):
            return byte, s
        if time.monotonic() - t0 > timeout_s:
            raise LinkError(f'timeout after {timeout_s} s, {describe(byte)}')
        time.sleep(poll_s)


def start(link):
    """START: commit the model upload, or release DDR after reading the results."""
    transact(link, START)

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


def upload_model(link, path, verify=True, baud=DEFAULT_BAUD, commit=True):
    """Upload a planar.py model image (each segment to its address, every block read back and
    checked unless verify is False), then START to commit it. Returns elapsed seconds."""
    size, segments = planar.read_model(path)
    s = check_owner(link)
    if not s['model_request']:
        raise LinkError('the board already has a model; reset the board (CPU_RESET) to load another')
    if size != s['size']:
        raise LinkError(f'{path} is for {size} x {size} input, the bitstream is {s["size"]}')
    nbytes = sum(len(d) for _, d in segments)
    print(f'{Path(path).name}: {nbytes} bytes in {len(segments)} segments, expected '
          f'{expected_upload_seconds(nbytes, baud, verify):.1f} s at {baud} baud '
          f'({"with" if verify else "without"} read-back)')
    took = 0.0
    for addr, data in segments:
        took += write_bytes(link, addr // 8, data, verify, label=f'{Path(path).name} @{addr:#x}')
    print(f'measured {took:.1f} s ({nbytes / max(took, 1e-9) / 1024:.1f} KB/s of model data)')
    if commit:
        start(link)
        byte, _ = wait_status(link, lambda s: s['model_ready'], 1.0)
        print(describe(byte))
    return took


def board_rows(size):
    """The layer table the bitstream was built with (hardware/rtl/planar_network_<size>.mem)."""
    return planar.read_table(planar.table_file(size))


def read_output(link, size):
    """Read the final output map (planar) while export_active; returns int8 [H, W, 425]."""
    check_owner(link)
    o = planar.output_region(board_rows(size))
    raw = read_block(link, o['base'] // 8, o['bytes'] // 8)
    return planar.unpack_planar(raw, o['H'], o['W'], o['C'])


def read_frame(link, size):
    """Read the raw camera crop while export_active; returns uint16 [size, size] RGB565."""
    check_owner(link)
    raw = read_block(link, planar.FRAME_BASE // 8, size * size // 4)
    return int_ref.unpack_frame(np.frombuffer(raw, '<u8'), size, size)


def frame_to_bgr(frame):
    """uint16 RGB565 [H, W] -> uint8 BGR [H, W, 3] by bit replication."""
    p = frame.astype(np.int64)
    r5, g6, b5 = p >> 11, (p >> 5) & 63, p & 31
    return np.stack([(b5 << 3) | (b5 >> 2), (g6 << 2) | (g6 >> 4), (r5 << 3) | (r5 >> 2)],
                    axis=-1).astype(np.uint8)


def memtest(link, mbytes, base_addr=0, seed=1):
    """Write mbytes of random data from word base_addr, read it all back, compare. Only while
    model_request (before the model upload)."""
    check_owner(link)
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
    the bytes would take on the UART. corrupt_next / drop_next inject faults.
    uart_owner() says whether READ and WRITE reach DDR; when it is False they get no response
    (the real bridge waits for DDR) and blocked_frames counts them."""

    def __init__(self, mem_words=1 << 24, status_byte=0x01, baud=DEFAULT_BAUD):
        self.mem = bytearray(8 * mem_words)
        self.status_byte = status_byte
        self.baud = baud
        self.inbuf = bytearray()
        self.outbuf = bytearray()
        self.start_pulses = 0
        self.frames = 0
        self.blocked_frames = 0
        self.wire_seconds = 0.0
        self.corrupt_next = False
        self.drop_next = False

    def uart_owner(self):
        """Whether the bridge reaches DDR now (system models override this)."""
        return True

    def on_start(self):
        """Hook for system models: called after the ACK of a START."""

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
            self._respond(cmd, ACK)
            self.on_start()
        elif not self.uart_owner():
            self.blocked_frames += 1
        elif cmd == WRITE:
            self.mem[8 * addr:8 * addr + len(payload)] = payload
            self._respond(cmd, ACK)
        else:
            self._respond(cmd, ACK, bytes(self.mem[8 * addr:8 * (addr + count)]))


def open_link(args):
    """Serial port (pyserial) or the loopback model."""
    if args.loopback_sim:
        return BridgeModel(baud=args.baud, status_byte=0xC0)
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
    sub.add_parser('start')
    m = sub.add_parser('memtest')
    m.add_argument('--mbytes', type=int, default=16)
    u = sub.add_parser('upload')
    u.add_argument('path', help='model image from software/golden/planar.py')
    u.add_argument('--no-verify', action='store_true')
    u.add_argument('--no-commit', action='store_true', help='do not send START afterwards')
    o = sub.add_parser('output')
    o.add_argument('npy')
    o.add_argument('--frame', help='also save the raw camera frame here (.npy)')
    args = p.parse_args()
    if not args.loopback_sim and not args.port:
        p.error('--port is required without --loopback-sim')
    link = open_link(args)
    if args.cmd == 'ping':
        ident, version = ping(link)
        print(f'PING ok: {ident.decode()} version {version}')
    elif args.cmd == 'status':
        print(describe(status(link)))
    elif args.cmd == 'start':
        start(link)
        print('START sent')
    elif args.cmd == 'memtest':
        sys.exit(1 if memtest(link, args.mbytes) else 0)
    elif args.cmd == 'upload':
        upload_model(link, args.path, verify=not args.no_verify, baud=args.baud,
                     commit=not args.no_commit)
    else:
        size = decode_status(status(link))['size']
        out = read_output(link, size)
        np.save(args.npy, out)
        print(f'output {out.shape} saved to {args.npy}')
        if args.frame:
            np.save(args.frame, read_frame(link, size))
            print(f'frame saved to {args.frame}')


if __name__ == '__main__':
    main()
