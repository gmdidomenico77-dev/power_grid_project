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


