"""PC app for the PicoTPU_Top demo: upload the model, wait for capture and run, show detections.

The board side is the selected array RTL system_controller.sv behind peripherals.sv. The board's center
button (BTNC) captures a frame and, pressed again, runs the network; the PC uploads the model,
polls STATUS (fpga_link.decode_status), reads the results and sends START to release DDR.
  demo.py --port PORT upload [--model FILE] [--fast]
      Model image from software/golden/planar.py (variant from PICOTPU_ARRAY, size from STATUS)
      to its DDR addresses, every block read back and checked unless --fast, then START
      (model_commit).
  demo.py --port PORT run [--check] [--out DIR] [--no-show]
      Waits for the two BTNC presses (capture, then run), polls STATUS until export_active,
      reads the raw size x size RGB565 frame and the planar output (13 x 13 x 425 at 416),
      sends START, dequantizes with format-<size>.json's last output_fractional_bits, decodes
      with the shared YOLO region decoder and NMS, draws the boxes with COCO labels on the
      frame. Saves DIR/frame.npy, DIR/output.npy, DIR/frame.png and DIR/detections.png;
      The live viewer updates on each capture. Press Q or Esc to quit.
      --no-show processes one capture. --check also runs the offline check.
  demo.py offline [--out DIR]
      int_ref on DIR/frame.npy (planar.camera_prep, the board's input) compared byte for byte
      with DIR/output.npy: prints MATCH or the first mismatching index.
--loopback-sim replaces the board by SystemModel (fpga_link.BridgeModel plus the controller's
behaviour, results from int_ref on the model read back from its DDR); it presses the button
itself. For run the model is preloaded; the camera sees --sim-image (upper-left crop of the
image scaled to 640 x 480, as the OV7670 crop) or a test pattern. --size picks 416 or 256.
"""
import argparse
import json
import sys
import time
from pathlib import Path

import cv2
import numpy as np

from host import fpga_link as fl
from host.yolo_decode import decoder, detect

int_ref, planar = fl.int_ref, fl.planar

MODEL_DIR = fl.SOFTWARE / 'models/tiny-yolov2-int8'
NAMES = fl.SOFTWARE / 'models/tiny-yolov2/coco.names'
PRESS_TIMEOUT_S = 600.0


def model_path(size):
    """Default model image for an input size."""
    return planar.model_path(size)


def output_fractional_bits(size):
    """Fractional bits of the final int8 logits (format-<size>.json, last layer)."""
    return json.loads((MODEL_DIR / f'format-{size}.json').read_text())['layers'][-1]['output_fractional_bits']


def upload(link, path=None, verify=True, baud=fl.DEFAULT_BAUD):
    """Upload the model image for the bitstream's size, then START (model_commit)."""
    size = fl.decode_status(fl.status(link))['size']
    return fl.upload_model(link, path or model_path(size), verify=verify, baud=baud)


def capture_and_run(link, prompt=print, on_poll=None):
    """Wait for the capture press and the run press, then for the results. Returns the run
    time in seconds measured from the PC (run press seen to export_active, within one STATUS
    poll). Raises LinkError when the capture or the network fails."""
    s = fl.decode_status(fl.status(link))
    if not s['model_ready']:
        raise fl.LinkError('the board has no model: run demo.py upload first')
    if s['export_active']:
        raise fl.LinkError('the board is holding earlier results: read them or send START first')
    if s['frame_armed']:
        prompt('press BTNC on the board to capture a frame')
        fl.wait_status(link, lambda s: not s['frame_armed'], PRESS_TIMEOUT_S, on_poll=on_poll)
        byte, s = fl.wait_status(link, lambda s: s['infer_armed'] or s['frame_armed'], 5.0, on_poll=on_poll)
        if not s['infer_armed']:
            raise fl.LinkError(f'capture failed, frame discarded: {fl.describe(byte)}')
    prompt('press BTNC again to run the network')
    fl.wait_status(link, lambda s: not s['infer_armed'], PRESS_TIMEOUT_S, on_poll=on_poll)
    t0 = time.monotonic()
    byte, s = fl.wait_status(link, lambda s: s['export_active'] or s['frame_armed'], 30.0, on_poll=on_poll)
    took = time.monotonic() - t0
    if not s['export_active']:
        raise fl.LinkError(f'the network reported an error (back to capture): {fl.describe(byte)}')
    return took


def detections(logits, image, frac):
    """int8 [G, G, 425] logits -> YOLO detections (region decoder + NMS) with
    boxes in the pixels of image."""
    decode = decoder(32 * logits.shape[0])
    blob = (logits.astype(np.float32) * 2.0 ** -frac).transpose(2, 0, 1)[None]
    decode.setInput(np.ascontiguousarray(blob))
    return detect(decode.forward(), image)


def draw(image, preds, names):
    """Copy of image with each detection's box and 'label confidence' drawn."""
    out = image.copy()
    for p in preds:
        x, y, w, h = p['box']
        color = tuple(int(v) for v in np.random.default_rng(p['class']).integers(64, 256, 3))
        cv2.rectangle(out, (x, y), (x + w, y + h), color, 2)
        label = f'{names[p["class"]]} {p["confidence"]:.2f}'
        (tw, th), _ = cv2.getTextSize(label, cv2.FONT_HERSHEY_SIMPLEX, 0.5, 1)
        top = max(y - th - 6, 0)
        cv2.rectangle(out, (x, top), (x + tw + 4, top + th + 6), color, -1)
        cv2.putText(out, label, (x + 2, top + th + 2), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (0, 0, 0), 1, cv2.LINE_AA)
    return out


def reference_output(frame, net=None):
    """int_ref result for a size x size RGB565 frame, as the board computes it."""
    size = frame.shape[0]
    net = net or int_ref.load_quantized(MODEL_DIR, size)
    return int_ref.run_layers(planar.camera_prep(frame), net)[0]


def compare_offline(frame, output, net=None):
    """int_ref on the board's frame vs the board's int8 output, byte for byte.
    Returns (True, 'MATCH') or (False, message naming the first mismatching index)."""
    want = reference_output(frame, net)
    got = np.asarray(output, dtype=np.int8)
    if got.shape != want.shape:
        return False, f'shape {got.shape}, expected {want.shape}'
    diff = np.flatnonzero(got.reshape(-1) != want.reshape(-1))
    if len(diff) == 0:
        return True, 'MATCH'
    i = int(diff[0])
    y, x, c = np.unravel_index(i, want.shape)
    return False, (f'MISMATCH: {len(diff)} of {want.size} bytes differ; first at index {i} '
                   f'(y {y}, x {x}, channel {c}): board {got.reshape(-1)[i]}, int_ref {want.reshape(-1)[i]}')


def run(link, out_dir, check=False, show=True, net=None, prompt=print, on_poll=None):
    """One demo run: wait for capture and run, read back, release, decode, draw, save.
    Returns the detections."""
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    took = capture_and_run(link, prompt, on_poll)
    size = fl.decode_status(fl.status(link))['size']
    frame = fl.read_frame(link, size)
    output = fl.read_output(link, size)
    fl.start(link)
    image = fl.frame_to_bgr(frame)
    preds = detections(output, image, output_fractional_bits(size))
    names = NAMES.read_text().split('\n')
    np.save(out_dir / 'frame.npy', frame)
    np.save(out_dir / 'output.npy', output)
    cv2.imwrite(str(out_dir / 'frame.png'), image)
    picture = draw(image, preds, names)
    cv2.imwrite(str(out_dir / 'detections.png'), picture)
    print(f'inference time about {1000 * took:.0f} ms (PC-measured, includes STATUS polling)')
    print(f'{len(preds)} detections:')
    for p in preds:
        print(f'  {names[p["class"]]:15s} {p["confidence"]:.2f}  box x {p["box"][0]} y {p["box"][1]} '
              f'w {p["box"][2]} h {p["box"][3]}')
    print(f'saved {out_dir}/frame.npy, output.npy, frame.png, detections.png')
    if check:
        print(compare_offline(frame, output, net)[1])
    if show:
        cv2.imshow(WINDOW, np.hstack((image, picture)))
    return preds


class SystemModel(fl.BridgeModel):
    """BridgeModel with system_controller's states and peripherals' STATUS byte. The capture
    writes the raw crop to FRAME and planar.camera_prep of it to MAP_A (CameraFrameWriter); the
    run rebuilds the network from DDR with the board's layer table (planar.net_from_ddr), runs
    int_ref step by step on the planar maps it reads, and writes each step to its output base.
    UART READ and WRITE reach DDR only in LOAD_MODEL and READ (export), as on the board.
    Each capture or run stays busy for busy_polls STATUS reads. press_button() is BTNC; with
    auto_press the model presses it itself once the PC has polled STATUS press_after times
    while the board waits for a press. capture_fails / run_fails make the next capture abort
    (camera_error) or the next run fail (net_error)."""

    def __init__(self, frame, size=416, busy_polls=2, auto_press=False, press_after=3, **kw):
        super().__init__(**kw)
        assert frame.shape == (size, size)
        self.frame, self.size = frame, size
        self.rows = planar.read_table(planar.table_file(size))
        self.busy_polls, self.auto_press, self.press_after = busy_polls, auto_press, press_after
        self.state, self.model_ready, self.camera_error = 'LOAD_MODEL', False, False
        self.capture_fails = self.run_fails = False
        self.busy_left = self.waiting_polls = self.presses = 0
        self.status_byte = self._status()

    def _status(self):
        bits = {'camera_error': self.camera_error, 'export_active': self.state == 'READ',
                'infer_armed': self.state == 'WAIT_INFER', 'frame_armed': self.state == 'WAIT_CAPTURE',
                'configured': True, 'model_ready': self.model_ready,
                'model_request': not self.model_ready, 'size_416': self.size == 416}
        return sum(bits[n] << i for i, n in enumerate(fl.STATUS_BITS))

    def uart_owner(self):
        return self.state in ('LOAD_MODEL', 'READ')

    def read_bytes(self, addr, n):
        return bytes(self.mem[addr:addr + n])

    def put_bytes(self, addr, data):
        self.mem[addr:addr + len(data)] = data

    def load_model(self, path):
        """Preload a model image and commit it, as upload + START would."""
        for addr, data in planar.read_model(path)[1]:
            self.put_bytes(addr, data)
        self.on_start()

    def on_start(self):
        if self.state == 'LOAD_MODEL':
            self.model_ready, self.state = True, 'WAIT_CAPTURE'
        elif self.state == 'READ':
            self.state = 'WAIT_CAPTURE'
        self.status_byte = self._status()

    def press_button(self):
        self.presses += 1
        if self.state in ('WAIT_CAPTURE', 'WAIT_INFER'):
            self.state = 'LOAD_FRAME' if self.state == 'WAIT_CAPTURE' else 'RUN'
            self.busy_left = self.busy_polls
        self.status_byte = self._status()

    def _capture(self):
        self.put_bytes(planar.FRAME_BASE, int_ref.pack_frame(self.frame).astype('<u8').tobytes())
        self.camera_error = self.capture_fails
        if self.capture_fails:
            self.capture_fails = False
            return 'WAIT_CAPTURE'
        self.put_bytes(planar.MAP_A, planar.pack_planar(planar.camera_prep(self.frame)))
        return 'WAIT_INFER'

    def _run(self):
        if self.run_fails:
            self.run_fails = False
            return 'WAIT_CAPTURE'
        net = planar.net_from_ddr(self.read_bytes, self.rows)
        for row, step in zip(self.rows, net):
            x = planar.unpack_planar(self.read_bytes(row['in'], planar.planar_bytes(row['h'], row['w'], row['cin'])),
                                     row['h'], row['w'], row['cin'])
            y = int_ref.run_layers(x, [step])[0]
            self.put_bytes(row['out'], planar.pack_planar(y))
        return 'READ'

    def _execute(self, cmd, addr, count, payload, sum_ok):
        if cmd == fl.STATUS and sum_ok:
            if self.state in ('LOAD_FRAME', 'RUN'):
                if self.busy_left == 0:
                    self.state = self._capture() if self.state == 'LOAD_FRAME' else self._run()
                else:
                    self.busy_left -= 1
            elif self.auto_press and self.state in ('WAIT_CAPTURE', 'WAIT_INFER'):
                self.waiting_polls += 1
                if self.waiting_polls >= self.press_after:
                    self.waiting_polls = 0
                    self.press_button()
            self.status_byte = self._status()
        super()._execute(cmd, addr, count, payload, sum_ok)


def sim_frame(size, image_path=None):
    """size x size RGB565 crop for --loopback-sim: an image scaled to 640 x 480 like the camera
    (int_ref.bgr_to_rgb565), upper-left crop as Ov7670FrameGrab; or a colour test pattern."""
    if image_path:
        return int_ref.bgr_to_rgb565(cv2.imread(str(image_path)))[:size, :size].copy()
    y, x = np.mgrid[:size, :size]
    return (((x * 32 // size) << 11) | ((y * 64 // size) << 5) | ((x + y) * 16 // size)).astype(np.uint16)


WINDOW = 'PicoTPU | camera and detections'


class ViewerClosed(Exception):
    pass


def poll_viewer():
    key = cv2.waitKey(1) & 0xff
    if key in (ord('q'), ord('Q'), 27) or cv2.getWindowProperty(WINDOW, cv2.WND_PROP_VISIBLE) < 1:
        raise ViewerClosed


def main():
    """Command line front end."""
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    p.add_argument('--port')
    p.add_argument('--baud', type=int, default=fl.DEFAULT_BAUD)
    p.add_argument('--loopback-sim', action='store_true', help='SystemModel, no hardware')
    p.add_argument('--sim-image', help='--loopback-sim run: image the simulated camera sees')
    p.add_argument('--size', type=int, choices=planar.SIZES, default=416, help='--loopback-sim only')
    sub = p.add_subparsers(dest='cmd', required=True)
    u = sub.add_parser('upload')
    u.add_argument('--model', help='model image (default path depends on PICOTPU_ARRAY)')
    u.add_argument('--fast', action='store_true', help='skip the read-back verification')
    r = sub.add_parser('run')
    r.add_argument('--check', action='store_true', help='also compare with int_ref (offline)')
    r.add_argument('--out', default='demo_out')
    r.add_argument('--no-show', action='store_true')
    o = sub.add_parser('offline')
    o.add_argument('--out', default='demo_out')
    args = p.parse_args()
    if args.cmd == 'offline':
        ok, message = compare_offline(np.load(Path(args.out) / 'frame.npy'), np.load(Path(args.out) / 'output.npy'))
        print(message)
        sys.exit(0 if ok else 1)
    if not args.loopback_sim and not args.port:
        p.error('--port is required without --loopback-sim')
    if args.loopback_sim:
        link = SystemModel(sim_frame(args.size, args.sim_image), args.size, auto_press=True, baud=args.baud)
        if args.cmd == 'run':
            link.load_model(model_path(args.size))
    else:
        import serial
        link = serial.Serial(args.port, args.baud, timeout=2)
    print(fl.describe(fl.status(link)))
    if args.cmd == 'upload':
        upload(link, args.model, verify=not args.fast, baud=args.baud)
    else:
        try:
            on_poll = None
            while True:
                run(link, args.out, check=args.check, show=not args.no_show, on_poll=on_poll)
                if args.no_show:
                    break
                on_poll = poll_viewer
                poll_viewer()
        except ViewerClosed:
            pass
        finally:
            if not args.no_show:
                cv2.destroyAllWindows()
            if not args.loopback_sim:
                link.close()


if __name__ == '__main__':
    main()
