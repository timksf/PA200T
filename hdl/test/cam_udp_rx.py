#!/usr/bin/env python3
"""Receive the PA200T camera stream (hdl/src/CamUdp.bsv) and save frames as PNG.

Each datagram carries a 12-byte big-endian header (magic 0x4353, frame, line, byte offset,
line length, data type, flags) and one chunk of a CSI-2 line. YUV422 (data type 0x1E, YUYV)
lines are converted to RGB.

Board setup: openocd -c "set udp_local_ip ..." -f pa200t_udp_setup.tcl, then enable streaming with
CAM_CTRL.STREAM_EN (cam_stream_on in pa200t_cam.tcl).

Usage: cam_udp_rx.py [--port 5001] [--out frames] [--frames 10] [--every 30]
Every frame is checked for completeness, only every --every-th is converted and saved (PNG encoding
is slower than 30 frames/s).
"""
import argparse
import socket
import struct
import time
from pathlib import Path

import numpy as np
from PIL import Image

HEADER = struct.Struct(">HHHHHBB")


def yuyv_to_rgb(lines):
    yuyv = np.frombuffer(b"".join(lines), dtype=np.uint8).reshape(len(lines), -1, 4).astype(np.float32)
    y0, u, y1, v = yuyv[..., 0], yuyv[..., 1] - 128, yuyv[..., 2], yuyv[..., 3] - 128
    y = np.stack([y0, y1], axis=-1).reshape(len(lines), -1)
    u = np.repeat(u, 2, axis=1)
    v = np.repeat(v, 2, axis=1)
    rgb = np.stack([y + 1.402 * v, y - 0.344 * u - 0.714 * v, y + 1.772 * u], axis=-1)
    return np.clip(rgb, 0, 255).astype(np.uint8)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=5001)
    ap.add_argument("--out", default="frames")
    ap.add_argument("--frames", type=int, default=10, help="frames to save, 0 runs forever")
    ap.add_argument("--every", type=int, default=30, help="save every n-th complete or partial frame")
    args = ap.parse_args()

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 16 << 20)
    sock.bind(("", args.port))

    cur = None
    lines = {}
    dt = 0
    saved = 0
    t0 = time.time()
    count = 0
    while args.frames == 0 or saved < args.frames:
        data = sock.recv(2048)
        if len(data) < HEADER.size:
            continue
        magic, frame, line, offset, length, dt_rx, flags = HEADER.unpack_from(data)
        if magic != 0x4353:
            continue
        if cur is None:
            cur = frame
            t0 = time.time()
        if frame != cur:
            # a new frame started: save the finished one if it is complete enough
            if lines:
                h = max(lines) + 1
                missing = h - len(lines)
                count += 1
                if count % args.every == 1 or args.every == 1:
                    width = len(next(iter(lines.values())))
                    full = [bytes(lines.get(i, bytearray(width))) for i in range(h)]
                    if dt == 0x1E:
                        img = Image.fromarray(yuyv_to_rgb(full))
                    else:
                        img = Image.fromarray(np.frombuffer(b"".join(full), dtype=np.uint8).reshape(h, -1))
                    name = out / ("frame_%05d.png" % cur)
                    img.save(name)
                    saved += 1
                    fps = count / (time.time() - t0)
                    print("%s: %dx%d, %d lines missing, %d frames received, %.1f fps" % (name, img.width, img.height, missing, count, fps))
                elif missing:
                    print("frame %d: %d lines missing" % (cur, missing))
            cur = frame
            lines = {}
        dt = dt_rx
        buf = lines.setdefault(line, bytearray(length))
        chunk = data[HEADER.size:]
        buf[offset:offset + len(chunk)] = chunk


if __name__ == "__main__":
    main()
