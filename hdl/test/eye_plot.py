#!/usr/bin/env python3
"""Eye and bathtub of the MIPI data lanes from the IDELAY tap sweeps (docs/mipi.md, 2026-11-28).

The sweeps set both lanes to the same IDELAYE2 tap (78.125 ps at 200 MHz) and counted long packets with good and bad CRC
for about 0.7 s per tap. A packet is 2406 bytes (header, 2400 payload bytes, CRC) over two lanes, 19248 bits, so the
packet error rate gives a bit error rate estimate, BER = -ln(1 - PER) / 19248. Taps without errors give an upper bound
(rule of three, 95 %), taps where nothing decodes a lower bound. The eye above the bathtub is a synthetic persistence
plot placed on the measured crossings; its vertical scale is not measured.

    python3 eye_plot.py [out.png]
"""
import math
import sys

import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.colors import LinearSegmentedColormap

TAP_PS = 78.125
BITS = 2406 * 8

# 672 Mb/s (Digilent 1080p30 RAW10 mode), tap: (long packets with good CRC, with bad CRC); None = nothing decodes
SWEEP_672 = {
    0: None, 2: (15762, 2663), 4: (18457, 0), 6: (18422, 0), 8: (18426, 0), 10: (18429, 0), 12: (18413, 0),
    14: (18458, 0), 16: (18408, 0), 18: None, 20: (46, 15858), 22: (18451, 0), 24: (18444, 0), 26: (18417, 0),
    28: (18434, 0), 31: (18458, 0),
}
# 420 Mb/s, pass / fail per tap
SWEEP_420 = {0: True, 4: True, 8: True, 13: True, 18: True, 24: False, 31: True}
CLOSED_FLOOR = -math.log(0.01) / BITS          # PER >= 99 %: the lower bound drawn for taps where nothing decodes

UI_PS = 1e6 / 667.0
UI_TAPS = UI_PS / TAP_PS                        # 19.2 taps
CROSS0 = -0.9                                   # crossing centre in taps, from the closed taps 0 and 18 and the graded 2 and 20

# light theme of the reference palette (dataviz skill, references/palette.md)
SURFACE, INK, INK2, GRID = "#fcfcfb", "#0b0b0b", "#52514e", "#e6e5e1"
BLUE, ORANGE = "#2a78d6", "#eb6834"


def ber(point):
    good, bad = point
    if bad == 0:
        return 3.0 / ((good + bad) * BITS), "bound"
    return -math.log(good / (good + bad)) / BITS, "value"


def persistence(x0, x1, nbins_x=700, nbins_y=260, traces=3000, seed=7):
    """synthetic NRZ eye: random bits, dual-Dirac plus Gaussian jitter on every edge, finite rise time"""
    rng = np.random.default_rng(seed)
    t = np.linspace(x0, x1, nbins_x)
    hist = np.zeros((nbins_y, nbins_x))
    first = math.floor((x0 - CROSS0) / UI_TAPS) - 1
    edges_nom = CROSS0 + UI_TAPS * np.arange(first, first + int((x1 - x0) / UI_TAPS) + 4)
    rise = 0.13 * UI_TAPS                       # 10-90 % about 0.25 UI, assumed
    for _ in range(traces):
        bits = rng.integers(0, 2, len(edges_nom) + 1) * 2 - 1
        jit = rng.choice([-0.9, 0.9], len(edges_nom)) + rng.normal(0.0, 0.35, len(edges_nom))
        v = np.full_like(t, float(bits[0]))
        for k, e in enumerate(edges_nom + jit):
            step = bits[k + 1] - bits[k]
            if step:
                v += 0.5 * step * (1 + np.tanh((t - e) / (rise / 2.2)))
        v += rng.normal(0.0, 0.03, len(t))
        yi = np.clip(((v + 1.35) / 2.7 * (nbins_y - 1)).astype(int), 0, nbins_y - 1)
        hist[yi, np.arange(nbins_x)] += 1
    return t, hist


def main(out):
    x0, x1 = -2.5, 33.0
    plt.rcParams.update({"font.family": "DejaVu Sans", "font.size": 9, "axes.edgecolor": GRID, "axes.labelcolor": INK2,
                         "xtick.color": INK2, "ytick.color": INK2, "axes.titlecolor": INK, "axes.titlesize": 10.5})
    fig, (ax_eye, ax_bt, ax_420) = plt.subplots(3, 1, figsize=(10, 8.4), sharex=True,
                                                gridspec_kw={"height_ratios": [3.2, 3.0, 0.75], "hspace": 0.12})
    fig.patch.set_facecolor(SURFACE)
    for ax in (ax_eye, ax_bt, ax_420):
        ax.set_facecolor(SURFACE)
        for s in ("top", "right"):
            ax.spines[s].set_visible(False)

    # clean windows (no errors) and closed regions, measured
    for ax in (ax_eye, ax_bt):
        for a, b in ((4, 16), (22, 31)):
            ax.axvspan(a, b, color=BLUE, alpha=0.07, lw=0)

    # eye
    t, hist = persistence(x0, x1)
    cmap = LinearSegmentedColormap.from_list("blue", [SURFACE, "#cfe0f6", "#8fb8ea", BLUE, "#123f78"])
    ax_eye.imshow(np.log1p(hist), origin="lower", aspect="auto", cmap=cmap, extent=(x0, x1, -1.35, 1.35), interpolation="bilinear")
    ax_eye.set_ylim(-1.65, 1.35)
    ax_eye.set_yticks([])
    ax_eye.set_ylabel("amplitude\n(normalized, not measured)")
    ax_eye.set_title("MIPI data lane eye at 672 Mb/s per lane, PA200T-Starlite + OV5640, reconstructed from the IDELAY sweep",
                     loc="left", pad=10)
    ax_eye.annotate("", xy=(2.7, 1.12), xytext=(16.6, 1.12), arrowprops=dict(arrowstyle="<->", color=INK, lw=1))
    ax_eye.text(9.65, 1.18, "error-free window ≥ 12 taps measured (4 to 16), ~13.5 taps ≈ 1.05 ns of the 1.50 ns UI",
                ha="center", va="bottom", color=INK, fontsize=8.5)
    ax_eye.annotate("", xy=(CROSS0, -1.42), xytext=(CROSS0 + UI_TAPS, -1.42), arrowprops=dict(arrowstyle="<->", color=INK2, lw=0.8))
    ax_eye.text(CROSS0 + UI_TAPS / 2, -1.48, f"1 UI = {UI_PS:.0f} ps = {UI_TAPS:.1f} taps", ha="center", va="top", color=INK2, fontsize=8)

    # bathtub
    ax_bt.set_yscale("log")
    ax_bt.set_ylim(1e-10, 1)
    vals, bounds, closed = [], [], []
    for tap, p in sorted(SWEEP_672.items()):
        if p is None:
            closed.append(tap)
            continue
        b, kind = ber(p)
        (vals if kind == "value" else bounds).append((tap, b))
    ax_bt.plot([v[0] for v in vals], [v[1] for v in vals], "o", color=BLUE, ms=8, mec=SURFACE, mew=2, zorder=4)
    for tap, b in vals:
        ax_bt.text(tap + 0.45, b * 1.6, f"{b:.1e}", color=INK, fontsize=8, va="bottom")
    ax_bt.plot([v[0] for v in bounds], [v[1] for v in bounds], "v", color=BLUE, ms=8, mfc=SURFACE, mew=1.6, zorder=4)
    ax_bt.plot(closed, [CLOSED_FLOOR] * len(closed), "^", color=BLUE, ms=8, mew=1.6, zorder=4)
    for tap in closed:
        ax_bt.annotate("", xy=(tap, 3e-2), xytext=(tap, CLOSED_FLOOR * 1.4), arrowprops=dict(arrowstyle="->", color=BLUE, lw=1))
    ax_bt.text(9.65, 1.6e-9, "no errors in ~18 400 packets per tap: BER < 8.5e-9 (95 %)", ha="center", va="top", color=INK2, fontsize=8)
    ax_bt.text(-2.2, 1.5e-1, "nothing decodes", color=INK2, fontsize=8)
    ax_bt.set_ylabel("bit error rate (estimate)")
    ax_bt.grid(axis="y", color=GRID, lw=0.6)
    ax_bt.set_title("Bathtub: measured bit error rate per tap, both lanes on the same tap", loc="left", pad=6)
    leg = [plt.Line2D([], [], ls="", marker="o", color=BLUE, ms=7, mec=SURFACE, mew=1.5, label="measured (CRC failures)"),
           plt.Line2D([], [], ls="", marker="v", color=BLUE, ms=7, mfc=SURFACE, mew=1.4, label="upper bound (no errors)"),
           plt.Line2D([], [], ls="", marker="^", color=BLUE, ms=7, mew=1.4, label="lower bound (no packet decodes)")]
    ax_bt.legend(handles=leg, loc="upper right", frameon=False, fontsize=8, labelcolor=INK2)

    # 420 Mb/s pass/fail
    for tap, ok in SWEEP_420.items():
        ax_420.plot(tap, 0, "o" if ok else "X", color=ORANGE, ms=8 if ok else 9, mec=SURFACE if ok else ORANGE, mew=1.5)
    ax_420.set_ylim(-1, 1)
    ax_420.set_yticks([0])
    ax_420.set_yticklabels(["420 Mb/s"])
    ax_420.text(24, -0.55, "fails", color=INK2, fontsize=8, ha="center", va="top")
    ax_420.text(0, -0.55, "UI = 30.5 taps: only one closed region falls in the 0 to 31 range", color=INK2, fontsize=8, va="top")
    ax_420.set_xlabel("IDELAYE2 tap (78.125 ps each), data delayed against the sampling clock")
    ax_420.set_xlim(x0, x1)
    ax_420.set_xticks(range(0, 33, 2))

    fig.text(0.01, 0.005, "Eye: synthetic persistence plot on the measured crossings (dual-Dirac ±0.9 taps, σ 0.35 taps, rise time assumed). "
             "Bathtub: packet CRC counts, BER = -ln(1 - PER) / 19248 bits.", color=INK2, fontsize=7.5)
    fig.savefig(out, dpi=150, facecolor=SURFACE, bbox_inches="tight")
    print(out)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "eye_672.png")
