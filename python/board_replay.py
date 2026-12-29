import sys
from pathlib import Path
import numpy as np

#repo root is one level up from this file
ROOT  = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "python"))
from lr_inference import load_model, quantize_model, quantize, classify_batch, QFormat

X_FMT = QFormat(16,8)
W_FMT = QFormat(16,1)

d=np.load(ROOT / "models" / "holdout_vectors.npz")
model = load_model(ROOT / "models" / "lr_weights.npz")

#ensure weights match bitstream
w_q, bias_q, w_sat = quantize_model(model, W_FMT, X_FMT)
assert w_q.tolist() == [4579, -9058, -2253, -1122, 1490, 9199, 729, -59, -11611]
assert bias_q == 95317
assert w_sat == 0

x_q, x_sat = quantize(d["X_std"], X_FMT)
assert x_sat == 0

#sort by original row then relay id so that each snapshot shows the same moment in time from each rela
order = np.lexsort((d['relay_id'], d['orig_row']))
rows = d["orig_row"][order].reshape(-1, 4)
assert np.all(rows == rows[:, :1])
assert np.all(d["relay_id"][order].reshape(-1, 4) == [1,2,3,4])
assert np.array_equal(rows[:, 0], d["snapshot_id"])

packed = x_q[order].reshape(-1, 36).astype(np.int32) #the DMa will send this

#expected hardware output
bits, _ = classify_batch(x_q, w_q, bias_q)
ref_or = bits[order].reshape(-1, 4).max(axis = 1)

#float bits regrouped the same way must give snapshot_or
float_or = d["relay_bit"][order].reshape(-1, 4).max(axis = 1)
assert np.array_equal(float_or, d["snapshot_or"])

n = len(ref_or)
agree = int(np.sum(ref_or == d["snapshot_or"]))
print(f"snapshots: {n}")
print(f"fixed-point vs. float model: {agree} / {n} ({agree / n:.6f})")


#-----hardware half: runs only on the board -----
import time
try:
    from pynq import Overlay, allocate
    HAVE_PYNQ = True
except ImportError:
    HAVE_PYNQ = False

if HAVE_PYNQ:
    #loads design_1.bit inot the fabric
    #design_1.hwh must sit beside it
    ol = Overlay(str(ROOT / "vivado" / "output" / "design_1.bit"))
    dma, lr, timer = ol.axi_dma_0, ol.lr_consensus_0, ol.axi_gpio_0

    #ap_start plus auto-restart (0x81). PYNQ doesn't start HLS kernels on its own
    # and without this the DMA receive side waits fever with no error
    lr.mmio.write(0x00, 0x81)
    print(f"kernel control register: {lr.mmio.read(0x00):#x}")

    inbuf = allocate(shape=(36,), dtype = np.int32)
    outbuf = allocate(shape=(1,), dtype = np.int32)

    def run_one(k):
        # one snapshot through the fabric: returns (bit, round trip ns, fabric cycles)
        inbuf[:] = packed[k]
        t0 = time.perf_counter_ns()
        inbuf.flush()                       # push the input out of the ARM cache into DDR
        dma.recvchannel.transfer(outbuf)    # arm the receive side first
        dma.sendchannel.transfer(inbuf)
        dma.sendchannel.wait()
        dma.recvchannel.wait()
        outbuf.invalidate()                 # drop any stale cached copy before reading
        bit = int(outbuf[0]) & 1
        t1 = time.perf_counter_ns()
        return bit, t1 - t0, timer.mmio.read(0x00)

    # one Attack and one Natural snapshot before trusting the full loop
    for k in (int(np.argmax(ref_or == 1)), int(np.argmax(ref_or == 0))):
        bit, ns, cyc = run_one(k)
        print(f"snapshot {k}: hw {bit}, ref {ref_or[k]}, {ns / 1000:.1f} us, {cyc} cycles")

    hw = np.zeros(n, dtype=np.int8)
    lat_ns = np.zeros(n, dtype=np.int64)
    cycles = np.zeros(n, dtype=np.int64)
    t_start = time.perf_counter()
    for k in range(n):
        hw[k], lat_ns[k], cycles[k] = run_one(k)
    wall = time.perf_counter() - t_start

    match = int(np.sum(hw == ref_or))
    print(f"hardware vs fixed-point reference: {match} / {n}")
    if match != n:
        print("first mismatches at:", np.flatnonzero(hw != ref_or)[:20])
    us = lat_ns / 1000
    print(f"round trip (us): median {np.median(us):.1f}, p99 {np.percentile(us, 99):.1f}, max {us.max():.1f}")
    print(f"fabric cycles: min {cycles.min()}, max {cycles.max()} "
          f"({cycles.min() * 10} to {cycles.max() * 10} ns at 100 MHz)")
    print(f"throughput: {n / wall:.0f} snapshots/s through this Python loop, against 120 needed")