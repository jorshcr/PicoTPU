"""PC app for the full demo (system_top): upload the model, capture and run, show detections.

The board side is hardware/rtl/SystemController.sv; commands are UART START frames with a mode
in the address field (1 MODEL_LOADED, 2 CAPTURE, 3 RUN, 4 CAPTURE_RUN) and the STATUS byte
(fpga_link.decode_status).
  demo.py --port PORT upload [--fast]
      model_256.bin to its DDR base, every block read back and checked unless --fast, then
      MODEL_LOADED.
  demo.py --port PORT run [--button] [--check] [--out DIR] [--no-show]
      CAPTURE then RUN over the UART (--button: wait for BTNU, or BTNC twice, on the board),
      poll STATUS until done, read the RGB565 frame and the 8 x 8 x 425 int8 output, dequantize
      with format-256.json's last output_fractional_bits, decode with quantize_int8.py's region
      decoder and NMS, draw the boxes with COCO labels on the frame. Saves DIR/frame.npy,
      DIR/output.npy, DIR/frame.png and DIR/detections.png; --check also runs the offline check.
  demo.py offline [--out DIR]
      int_ref.run_network on DIR/frame.npy compared byte for byte with DIR/output.npy:
      prints MATCH or the first mismatching index.
--loopback-sim replaces the board by SystemModel (fpga_link.BridgeModel plus the controller's
behaviour computed with int_ref); for run, the model is preloaded and the frame is
--sim-image (any image, through int_ref.bgr_to_rgb565) or a test pattern.
"""
import argparse
import json
import sys
import time
from pathlib import Path

import cv2
import numpy as np

import fpga_link as fl
import show_frame

sys.path.insert(0, str(fl.SOFTWARE / 'golden'))
sys.path.insert(0, str(fl.SOFTWARE))
import int_ref                                      # noqa: E402
import export_ddr                                   # noqa: E402

MODEL_DIR = fl.SOFTWARE / 'models/tiny-yolov2-int8'
NAMES = fl.SOFTWARE / 'models/tiny-yolov2/coco.names'
MODE_MODEL_LOADED, MODE_CAPTURE, MODE_RUN, MODE_CAPTURE_RUN = 1, 2, 3, 4
BUSY_STATES = {'START_CAPTURE', 'WAIT_CAPTURE', 'START_PREP', 'WAIT_PREP', 'START_RUN',
               'WAIT_RUN', 'DONE'}


def output_fractional_bits():
    """Fractional bits of the final int8 logits (format-256.json, last layer)."""
    return json.loads((MODEL_DIR / 'format-256.json').read_text())['layers'][-1]['output_fractional_bits']


def describe(byte):
    """STATUS byte as one line of text."""
    s = fl.decode_status(byte)
    if s['error']:
        what = 'capture error' if s['error_step'] == fl.CAPTURE_ERROR_STEP else f'network error at step {s["error_step"]}'
    else:
        what = s['state'] + (', done' if s['done'] else '')
    return (f'STATUS {byte:#04x}: {what}; model {"loaded" if s["model_loaded"] else "not loaded"}'
            f'{", frame ready" if s["frame_ready"] else ""}')


def wait_status(link, test, timeout_s, poll_s=0.005):
    """Poll STATUS until test(decoded) is true; returns (byte, decoded) or raises LinkError."""
    t0 = time.monotonic()
    while True:
        byte = fl.status(link)
        s = fl.decode_status(byte)
        if test(s):
            return byte, s
        if time.monotonic() - t0 > timeout_s:
            raise fl.LinkError(f'timeout after {timeout_s} s, {describe(byte)}')
        time.sleep(poll_s)


def upload(link, path, verify=True, baud=fl.DEFAULT_BAUD, layout=None):
    """Upload model_256.bin to its base word, then send MODEL_LOADED."""
    layout = layout or fl.load_layout()
    fl.upload_file(link, path, layout['model_bin']['base_word'], verify=verify, baud=baud)
    fl.start(link, MODE_MODEL_LOADED)
    byte, s = wait_status(link, lambda s: s['model_loaded'], 1.0)
    print(describe(byte))


def capture_and_run(link, button=False, timeout_s=10.0):
    """Capture, prepare and run once. Returns the run time in seconds measured from the PC
    (START RUN sent, or WAIT_RUN first seen with --button, to done; within one STATUS poll).
    Raises LinkError on a capture or network error."""
    if not fl.decode_status(fl.status(link))['model_loaded']:
        raise fl.LinkError('the board has no model: run demo.py upload first')
    if button:
        print('press BTNU on the board (or BTNC twice)')
        wait_status(link, lambda s: s['state'] in BUSY_STATES, 600.0)
        byte, s = wait_status(link, lambda s: s['state'] in ('START_RUN', 'WAIT_RUN') or s['done'] or s['error'],
                              timeout_s)
    else:
        fl.start(link, MODE_CAPTURE)
        byte, s = wait_status(link, lambda s: s['frame_ready'] or s['error'], timeout_s)
        if not s['error']:
            fl.start(link, MODE_RUN)
    t0 = time.monotonic()
    if not s['error']:
        byte, s = wait_status(link, lambda s: s['done'] or s['error'], timeout_s)
    took = time.monotonic() - t0
    print(describe(byte))
    if s['error']:
        raise fl.LinkError(describe(byte))
    return took


def detections(logits, image, frac):
    """int8 [8, 8, 425] logits -> quantize_int8.py detections (region decoder + NMS) with boxes
    in the pixels of image."""
    from quantize_int8 import decoder, detect
    decode = decoder(256)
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


def compare_offline(frame, output, net=None):
    """int_ref.run_network on the RGB565 frame vs the board's int8 output, byte for byte.
    Returns (True, 'MATCH') or (False, message naming the first mismatching index)."""
    want, _ = int_ref.run_network(frame, net)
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


def run(link, out_dir, button=False, check=False, show=True, net=None):
    """One demo run: capture, run, read back, decode, draw, save. Returns the detections."""
    layout = fl.load_layout()
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    took = capture_and_run(link, button)
    frame = show_frame.read_frame(link, layout)
    output = fl.read_output(link, layout)
    image = show_frame.frame_to_bgr(frame)
    preds = detections(output, image, output_fractional_bits())
    names = NAMES.read_text().split('\n')
    np.save(out_dir / 'frame.npy', frame)
    np.save(out_dir / 'output.npy', output)
    cv2.imwrite(str(out_dir / 'frame.png'), image)
    picture = draw(image, preds, names)
    cv2.imwrite(str(out_dir / 'detections.png'), picture)
    print(f'inference time {1000 * took:.0f} ms (PC-measured; the board display shows the exact count)')
    print(f'{len(preds)} detections:')
    for p in preds:
        print(f'  {names[p["class"]]:15s} {p["confidence"]:.2f}  box x {p["box"][0]} y {p["box"][1]} '
              f'w {p["box"][2]} h {p["box"][3]}')
    print(f'saved {out_dir}/frame.npy, output.npy, frame.png, detections.png')
    if check:
        print(compare_offline(frame, output, net)[1])
    if show:
        cv2.imshow('detections', picture)
        cv2.waitKey(0)
    return preds


class SystemModel(fl.BridgeModel):
    """BridgeModel with SystemController's commands and STATUS byte, results from int_ref:
    CAPTURE writes self.frame to FRAME and int_ref.frame_prep of it to the input map, RUN runs
    the network rebuilt from the uploaded model words on the input map and writes OUTPUT.
    Each command shows its busy state for busy_polls STATUS reads before it completes.
    press_button() starts a capture and run like BTNU."""

    def __init__(self, frame, layout=None, busy_polls=2, **kw):
        super().__init__(**kw)
        self.frame = frame
        self.layout = layout or fl.load_layout()
        self.busy_polls = busy_polls
        self.model_loaded = self.frame_ready = self.done = self.error = False
        self.pending, self.busy_left = None, 0
        self.status_byte = self._status()

    def _status(self):
        if self.pending is not None:
            running = self.pending == MODE_RUN or (self.pending == MODE_CAPTURE_RUN and self.busy_left <= 1)
            code = fl.SYSTEM_STATES.index('WAIT_RUN' if running else 'WAIT_CAPTURE')
        else:
            code = fl.SYSTEM_STATES.index('CAPTURED' if self.frame_ready else
                                          'READY' if self.model_loaded else 'WAIT_MODEL')
        return (self.frame_ready << 7 | self.model_loaded << 6 | self.error << 5 | self.done << 4 | code)

    def _words(self, base, count):
        return np.frombuffer(bytes(self.mem[8 * base:8 * (base + count)]), '<u8')

    def _put(self, base, words):
        data = np.asarray(words, dtype='<u8').tobytes()
        self.mem[8 * base:8 * base + len(data)] = data

    def _capture(self):
        self._put(self.layout['regions']['FRAME']['base'], int_ref.pack_frame(self.frame))
        self._put(self.layout['input']['base'], int_ref.pack_fmap(int_ref.frame_prep(self.frame)))
        self.frame_ready = True

    def _run(self):
        i, o, m = self.layout['input'], self.layout['output'], self.layout['model_bin']
        n = -(-i['W'] // 8) * i['H'] * i['C']
        x = int_ref.unpack_fmap(self._words(i['base'], n), i['H'], i['W'], i['C'])
        net = export_ddr.net_from_words(self._words(m['base_word'], m['words']), self.layout)
        self._put(o['base'], int_ref.pack_fmap(int_ref.run_layers(x, net)[0]))
        self.frame_ready, self.done = False, True

    def on_start(self, mode):
        if mode == MODE_MODEL_LOADED:
            self.model_loaded = True
        elif mode in (MODE_CAPTURE, MODE_RUN, MODE_CAPTURE_RUN) and self.model_loaded and self.pending is None:
            self.pending, self.busy_left = mode, self.busy_polls
            self.done = self.error = False
            if mode != MODE_RUN:
                self.frame_ready = False
        self.status_byte = self._status()

    def press_button(self):
        """BTNU: capture and run."""
        self.on_start(MODE_CAPTURE_RUN)

    def _execute(self, cmd, addr, count, payload, sum_ok):
        if cmd == fl.STATUS and sum_ok and self.pending is not None:
            if self.busy_left == 0:
                if self.pending in (MODE_CAPTURE, MODE_CAPTURE_RUN):
                    self._capture()
                if self.pending in (MODE_RUN, MODE_CAPTURE_RUN):
                    self._run()
                self.pending = None
            else:
                self.busy_left -= 1
            self.status_byte = self._status()
        super()._execute(cmd, addr, count, payload, sum_ok)


def sim_frame(image_path=None):
    """RGB565 frame for --loopback-sim: an image through int_ref.bgr_to_rgb565, or a pattern."""
    if image_path:
        return int_ref.bgr_to_rgb565(cv2.imread(str(image_path)))
    from gen_system_tests import camera_frame
    return camera_frame()


def main():
    """Command line front end."""
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    p.add_argument('--port')
    p.add_argument('--baud', type=int, default=fl.DEFAULT_BAUD)
    p.add_argument('--loopback-sim', action='store_true', help='SystemModel, no hardware')
    p.add_argument('--sim-image', help='--loopback-sim run: image the simulated camera sees')
    sub = p.add_subparsers(dest='cmd', required=True)
    u = sub.add_parser('upload')
    u.add_argument('--model', default=str(MODEL_DIR / 'model_256.bin'))
    u.add_argument('--fast', action='store_true', help='skip the read-back verification')
    r = sub.add_parser('run')
    r.add_argument('--button', action='store_true', help='wait for a button press on the board')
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
        link = SystemModel(sim_frame(args.sim_image), baud=args.baud)
        if args.cmd == 'run':
            link._put(fl.load_layout()['model_bin']['base_word'],
                      np.fromfile(MODEL_DIR / 'model_256.bin', dtype='<u8'))
            link.on_start(MODE_MODEL_LOADED)
            if args.button:
                link.press_button()
    else:
        import serial
        link = serial.Serial(args.port, args.baud, timeout=2)
    print(describe(fl.status(link)))
    if args.cmd == 'upload':
        upload(link, args.model, verify=not args.fast, baud=args.baud)
    else:
        run(link, args.out, button=args.button, check=args.check, show=not args.no_show)


if __name__ == '__main__':
    main()
