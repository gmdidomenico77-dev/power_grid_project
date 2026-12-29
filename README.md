# Relay-Local Attack Detection for Power Grids on FPGA

A fixed-point logistic regression classifier that distinguishes cyber attacks from
natural faults on a power transmission system, implemented in FPGA fabric so that
each protective relay can classify its own measurements locally. Four relay-local
classifiers are combined with a one-bit consensus rule, which recovers most of the
accuracy of a centralized model while sending four bits across the network instead
of thirty-six measurements. The design runs on a Pynq-Z2 board and matches its
integer reference on every one of the 15,494 held-out snapshots.

| | |
| --- | --- |
| **Architecture** | 4 relay-local classifiers, 1 bit each, combined by an OR gate |
| **Detection** | 0.5214 macro F1 held out, 68.1% of a centralized model's gain over baseline |
| **Bandwidth** | 4 bits per snapshot instead of 32 feature values and 4 flags |
| **Latency** | 44 cycles (440 ns) measured in the fabric, against an 8.33 ms PMU sample period |
| **End to end** | 1.15 ms median round trip through Python and DMA, 2.13 ms worst case |
| **Fabric** | classifier 1.7% LUT, 16.4% DSP, no BRAM; full system 8.7% LUT on a Zynq-7020 |
| **Verification** | 15,494 / 15,494 held-out snapshots bit-exact on the board |
| **Status** | running on a Pynq-Z2, bitstream built from a committed Tcl script |

Every figure above is reproducible from this repository. The hardware figures come
from one run of `python/board_replay.py` on the board, saved with its printed output
in `notebooks/hardware_replay.ipynb`. The 440 ns is the classifier itself, counted in
hardware, while the 1.15 ms is the whole round trip through Python, the driver, and
the DMA. They measure different things, so I report them separately; see
[Running on the board](#running-on-the-board).

This extends a prior research project on the same dataset. That work asked what the
smallest set of PMU features is that a single relay could compute online at 120 Hz,
and whether a model trained on three relays generalizes to a fourth. The honest
answer was that a single relay does not have enough context for reliable detection,
and that grids would need multi-relay consensus. This project builds and measures
that consensus architecture in hardware.

## Problem

The dataset models a 3-bus, 2-line transmission system with four protective relays,
each containing a Phasor Measurement Unit sampling at 120 Hz. Distance relays trip
on apparent impedance, so an attacker who wants to cause a spurious trip spoofs
exactly that signal. The detection task is to separate genuine faults from injected
data using only what a relay can measure.

The constraint that makes this a hardware problem is the sample period. At 120 Hz a
relay has 8.33 ms between measurements, and any detection that cannot finish inside
that window is not usable for protection.

## Approach

Each relay runs an identical 9-input logistic regression over a reduced feature set:
eight PMU-derived features plus a binary flag marking an open breaker. Inference is
a dot product followed by a sign test, which is nine multiply-accumulates in
hardware. No sigmoid is required, since the sigmoid is monotonic and the decision
threshold maps to a sign test on the raw score.

Gradient boosting was evaluated as an alternative and rejected on measured grounds.
At full size it scores higher than logistic regression (0.5150 against 0.4732 macro
F1 under grouped cross-validation), but at a size that fits the fabric as
combinational logic (50 trees, depth 4) it drops to 0.4299, below the linear model.
The accuracy advantage of boosting is not available at deployable scale on this task.

## Results

All figures are macro F1. The floor is the always-predict-Attack baseline, which for
a class balance of p equals p / (1 + p).

### Held-out test set

Three recording sessions (data6, data11, data15) were held out by source file before
any model selection and scored once. 15,494 snapshots, attack rate 0.7018.

| Method | Accuracy | Precision | Recall | Macro F1 |
| --- | --- | --- | --- | --- |
| Any relay says Attack (OR, 4 bits) | 0.5614 | 0.7242 | 0.6058 | 0.5214 |
| Mean of relay scores | 0.5277 | 0.7303 | 0.5185 | 0.5080 |
| Majority vote, tie to Attack | 0.5201 | 0.7158 | 0.5243 | 0.4966 |
| Relay R4 alone | 0.5145 | 0.7176 | 0.5081 | 0.4945 |
| Relay R1 alone | 0.5128 | 0.7147 | 0.5090 | 0.4921 |
| Relay R3 alone | 0.4950 | 0.7230 | 0.4547 | 0.4845 |
| Relay R2 alone | 0.4932 | 0.7214 | 0.4525 | 0.4827 |
| Majority vote, tie to Natural | 0.4733 | 0.7171 | 0.4123 | 0.4674 |
| Unanimous Attack (AND) | 0.4606 | 0.7173 | 0.3820 | 0.4575 |
| Always Attack (floor) | 0.7018 | 0.7018 | 1.0000 | 0.4124 |

### Consensus against centralization

| Configuration | Inputs on the wire | Macro F1 | Gain over floor |
| --- | --- | --- | --- |
| Floor | none | 0.4124 | 0.0000 |
| Best single relay | 9 local features | 0.4945 | 0.0821 |
| OR consensus, 4 relays | 4 bits | 0.5214 | 0.1090 |
| Centralized, all relays | 32 features + 4 flags | 0.5724 | 0.1600 |

The OR consensus recovers 68.1 percent of the centralized model's gain over the
floor. The centralized model needs all thirty-two measurements plus four flags from
four relays at every snapshot. The consensus rule needs one bit per relay.

### Why OR and not majority vote

Requiring relays to agree makes detection worse, and the vote threshold sweep is
monotone in the held-out data:

| Relays that must say Attack | Macro F1 |
| --- | --- |
| 1 (OR) | 0.5214 |
| 2 (majority) | 0.4966 |
| 3 | 0.4674 |
| 4 (AND) | 0.4575 |

An attack on this topology is a local event. The relay nearest to it sees a clear
signature and the other three barely register it, so demanding confirmation discards
the signal. Majority vote gains essentially nothing over the best individual relay
(0.4966 against 0.4945). Lowering the bar to one relay is what works.

The combiner and vote threshold were selected on training data by sweeping all four
thresholds, then committed to this repository before the held-out set was scored. The
rule that won on training also won on the holdout, with the ranking of all nine
methods preserved except for a swap between R2 and R3.

![Consensus against centralization](figures/fig9_consensus.png)

**Figure 9.** Held-out macro F1 (data6, data11, data15) by detection architecture. OR
consensus across four relay-local classifiers recovers 68.1% of the centralized
model's gain over the always-predict-Attack floor, transmitting four bits per snapshot
rather than 32 feature values and 4 flags.

## Hardware architecture

![System architecture](figures/fig10_architecture.png)

**Figure 10.** Signal path from PMU measurement to consensus decision. Each relay
contributes nine features, which the ARM processing system caps, standardizes and
quantizes before handing 16-bit integers to the fabric. Each LR core performs nine
multiply-accumulates and a sign test, emitting one bit. A single OR gate combines the
four bits.

Each LR core is a 9-input fixed-point dot product, a bias add, and a sign test,
producing one bit. The consensus layer is a single OR gate. Four cores and the gate
run on one Zynq-7020 (Pynq-Z2).

In a deployed system the four classifiers would sit on four physically separate
relays, each with its own fabric, and only the four bits would travel between them.
This implementation places all four cores plus the gate on a single chip, which is
what makes the resource figures meaningful: four complete relay classifiers occupy
1.7% of one Zynq-7020.

The hardware and software boundary is drawn deliberately. The host, meaning the ARM
processing system running Python, reads the features, caps `PA:Z` at the training
quantile, derives the `PA:Z__open` flag, standardizes to z-scores, quantizes, and
packs the DMA buffer. The fabric does four dot products, four sign tests, and one OR
gate. Standardization and signal conditioning are fixed affine operations that in a
real relay would live in the analog front end, not in the classifier. Keeping them on
the host means the fabric implements the classifier and nothing else.

### Synthesis results

Vitis HLS 2024.1, target `xc7z020clg400-1`, 10 ns clock (100 MHz).

| Metric | Value | |
| --- | --- | --- |
| Latency | 46 cycles | 460 ns at 100 MHz |
| Latency variance | none | min equals max |
| Critical path | 6.082 ns | against a 10 ns target |
| LUT | 922 | 1.7% of 53,200 |
| FF | 1,242 | 1.2% of 106,400 |
| DSP | 36 | 16.4% of 220 |
| BRAM | 0 | |

Three things in that table are worth reading carefully.

**Latency is deterministic.** Minimum and maximum are both 46 cycles, so no input
makes the detector slower. A protection system needs a guaranteed worst case rather
than a good average, and this design has one by construction.

**36 of the 46 cycles are data movement.** The inner loop reports 36 cycles at an
initiation interval of 1, which is the 36 input words arriving one per clock. All 36
multiplies, the four comparisons, and the OR happen in roughly the remaining ten
cycles. The arithmetic is not the bottleneck and was never going to be.

**36 DSP slices is exactly 4 relays times 9 weights.** Every multiply is instantiated
in physical hardware and runs in parallel, which is what the `UNROLL` pragmas were
for. At 1.7% of the LUT fabric, four complete relay classifiers plus the consensus
gate occupy a small corner of a $200 board.

### Verification

| Stage | Result |
| --- | --- |
| C simulation | 100 / 100 snapshots matched |
| C/RTL co-simulation | PASS, 100 / 100 |
| Maximum stream depth observed | 36 |
| Hardware, Pynq-Z2 | 15,494 / 15,494 held-out snapshots matched |

Both simulation stages use the same 100 test vectors, drawn from training files only
and stratified 50/50 by class. The hardware stage uses the entire held-out set.
Expected outputs in every stage come from the fixed-point Python reference in
`python/lr_inference.py` rather than from the float model, so the pass criterion is
exact equality rather than a tolerance.

Exact agreement is achievable here by construction. The host quantizes, so the fabric
receives integers and performs no rounding at all: 16-bit multiplies accumulated into
a 40-bit register and compared against zero. Any disagreement between the Python
reference and the hardware would be a bug, not a rounding artifact.

The full synthesis report is in `docs/lr_consensus_csynth.rpt`.

### Running on the board

The design runs on a Pynq-Z2 board with PYNQ 3.1.1. The bitstream comes from
`vivado/build_bd.tcl`, a single batch run of Vivado 2024.1, which I ran on an AWS EC2
instance over SSH because Vivado needs around 100 GB and does not fit on my laptop.
That machine had no GUI, so the whole block design is written out in Tcl rather than
clicked together in IP Integrator. That constraint ended up being the reason the build
is reproducible, since deleting the build folder and rerunning the script rebuilds the
bitstream from scratch with no manual steps.

The block design holds the Zynq processing system, an AXI DMA in simple mode, the
exported `lr_consensus` IP exactly as it passed co-simulation, and a small cycle
counter I wrote for measurement (`vivado/src/stream_timer.v`). For each snapshot, the
ARM core writes the 36 quantized values into memory, the DMA streams them into the
kernel over AXI4-Stream through the HP0 port, and the one-word result streams back the
same way. The full design meets timing at 100 MHz with 2.439 ns of slack.

| Measurement | Result |
| --- | --- |
| Agreement with the integer reference | 15,494 / 15,494 snapshots, bit for bit |
| Fabric latency | 44 cycles (440 ns) in 15,324 of 15,494 runs, never above 71 |
| End-to-end round trip | 1.15 ms median, 1.30 ms p99, 2.13 ms worst |
| Throughput | 743 snapshots per second through a Python loop, against 120 needed |
| Timing | 2.439 ns slack at 100 MHz |
| Full system | 4,621 LUT (8.7%), 6,392 FF (6.0%), 36 DSP (16.4%), 2 BRAM tiles (1.4%) |

**The comparison is against the integer reference, not the float model.** The
expected bit for every snapshot comes from `python/lr_inference.py`, which performs
the same integer arithmetic as the fabric, so the bar is exact equality and a single
mismatch would mean a bug. The answers stored in `holdout_vectors.npz` come from the
float model instead, and 19 of the 15,494 differ from the fixed-point version
(0.998774 agreement). That gap is the cost of quantization rather than a hardware
error, and it is a separate number from the hardware result. In other words, the
hardware matches the fixed-point model on every snapshot, and the fixed-point model
matches the float model on 15,475 of them.

**44 cycles, counted in hardware.** Python cannot time 440 ns, since a single function
call on the ARM core takes about as long. To measure the classifier on the chip
itself, I wrote a counter that sits on both AXI-Stream links as plain wires, so it adds
no latency and changes no data. It starts on the clock cycle the first input word is
accepted, stops on the cycle the result word is accepted, counts both ends, and
Python reads it through an AXI GPIO after every snapshot. In 15,324 of the 15,494 runs
(98.9%) it read exactly 44 cycles. Synthesis reports 46, and I hold that the two agree
rather than conflict: the HLS figure runs from `ap_start` to `ap_done`, which most
likely includes a cycle of handshake on each side that the counter does not see. The
other 170 runs took between 46 and 71 cycles. The kernel's arithmetic has a fixed
latency, so the most likely cause is the DMA waiting on memory through HP0 and
either not delivering an input word on every clock or not accepting the result right
away. I have not measured that directly, so it is an inference rather than a result.

**1.15 ms end to end, and why my estimate was wrong.** Before the board ran, this
README predicted that end-to-end latency would land in the tens of microseconds. The
measured median is 1.15 ms, more than ten times the top of that range. Almost all of
it is software: building each DMA transfer from Python, flushing and invalidating the
ARM cache, and polling the driver until the transfer completes. The fabric's share of
a 1,150 µs round trip is 440 ns, about 0.04 percent. Even so, the slowest of the
15,494 round trips, 2.13 ms, still finishes with more than 6 ms to spare inside the
8.33 ms window between PMU samples, and the median is about seven times faster than
the window requires. The figure is timed with `time.perf_counter_ns()` from the moment
the filled buffer is handed to the DMA until the result bit is back in Python.

**Throughput.** Pushing all 15,494 snapshots through one at a time, a Python loop
reached 743 snapshots per second, about six times the 120 per second a relay needs.
That rate is set by the loop rather than the hardware, so it is a lower bound.

## Evaluation protocol

Rows in this dataset are 99.92 percent autocorrelated in contiguous blocks, so a
random train/test split places near-duplicate neighbors on both sides and inflates
every metric. Published results on this dataset that use a random split are not
comparable to the numbers above.

Every figure here uses `StratifiedGroupKFold` grouped by source file, so an entire
recording session is either wholly in training or wholly in test. The held-out set is
three whole source files.

Feature selection was re-derived on the twelve training files alone, after the holdout
was carved out, using SHAP rankings averaged over five folds rather than a single
fold. Three features rank identically in all five folds (`PM2:V`, `PM1:V`, `PM5:I`).
Ranks six through ten are a statistical tie, so the tail of the selected set is not
stable and is reported as such.

## Design decisions

Each of the choices below was made against a measurement rather than a preference,
and in several cases the measurement overturned what I had originally planned to do.

**Logistic regression rather than gradient boosting.** The original intent was to
implement whichever model performed best, and under the grouped protocol that was
XGBoost at 0.5150 macro F1 against logistic regression's 0.4732. However, a 300-tree
ensemble at depth 6 comes to roughly 18,900 comparison nodes, which does not fit on a
Zynq-7020 as combinational logic. I therefore retrained XGBoost at a size that does
fit, 50 trees at depth 4, and evaluated it under the same grouped cross-validation on
the same twelve training files. It returned 0.4299, which is below the linear model
and only 0.013 above the always-predict-Attack floor. Specifically, this demonstrates
that the accuracy advantage of boosting on this task is not available at deployable
scale, so the relay-local classifier is logistic regression.

**Eight features rather than five.** The reduction curve puts the knee at k=8 by the
same within-1% rule used in the research phase, and k=5 misses that bar by 0.0051.
Since k=8 pulls `PA:Z` back into the feature set, it also reintroduces the infinity
policy and the `PA:Z__open` flag, giving nine model inputs instead of five. I kept
k=8 because the rule was fixed before the curve was run, and because preprocessing
happens on the host, where four additional inputs cost essentially nothing.

**Separate fixed-point formats for inputs and weights.** My starting plan specified
Q8.8, meaning eight integer and eight fractional bits for everything. However, once
the frozen coefficients were in front of me it became clear that one shared format
could not work, since the weights all sit inside plus or minus 0.355 while the
standardized inputs reach 85. Q8.8 resolves to 0.0039, and because a value rounds to
zero below half a step, any coefficient under 0.00195 disappears entirely. `PA2:VH`
is 0.001808. In other words, the format I started with would have silently deleted a
feature, and the hardware would have run perfectly while computing something other
than the model I validated. I split the two instead: `ap_fixed<16,8>` for inputs,
which covers the measured training range, and `ap_fixed<16,1>` for weights, which
holds every coefficient to within 0.44%.

![Quantization thresholds](figures/fig8_quantization.png)

**Figure 8.** Weight magnitudes against the rounding thresholds of two fixed-point
formats. A coefficient below half a quantization step rounds to zero. `PA2:VH` at
0.001808 falls below the Q8.8 threshold of 0.00195 and is eliminated; Q1.15 holds
every coefficient to within 0.44%.

**Input range measured on training data, not the holdout.** The first version of the
format sweep measured saturation against the held-out files, which top out at a
z-score of 13.4, and every candidate came back clean. The training files reach 85.5,
roughly six times further. Had I chosen the format from that sweep, real inputs would
have been clipped in deployment with nothing to indicate it. The sweep now measures
saturation against training z-scores, which is where a format decision belongs, and
the holdout only confirms afterward that nothing clips.

**The format that never clips over the one that scored higher.** Narrower integer
ranges actually scored slightly better, with `ap_fixed<16,5>` reaching 0.999806
consensus agreement against 0.998774 for the format I selected. That is not a
contradiction, since a narrower range buys fractional precision and the values that
get clipped sit far past the decision boundary anyway. However, those formats clip 42
real training values, and I hold that a claim requiring no caveat is worth more than
a thousandth of a point of agreement.

**OR consensus rather than majority vote.** Requiring relays to agree makes detection
worse, and the vote-threshold sweep is monotone across all four settings. An attack
on this topology is a local event, so the relay nearest to it registers a clear
signature while the other three barely see anything; demanding confirmation therefore
discards the signal rather than reinforcing it. Majority vote gains almost nothing
over the best individual relay, 0.4966 against 0.4945. The threshold was swept on
training data and committed to this repository before the held-out set was scored.

**Preprocessing on the host, classifier in the fabric.** Capping `PA:Z`, deriving the
open-breaker flag, standardizing to z-scores, and quantizing all happen on the ARM
processing system; the fabric does four dot products, four sign tests, and one OR.
Standardization is a fixed affine map that in a real relay would live in the analog
front end rather than in the detector, so this is not a shortcut, it is the correct
place to draw the line. It also means the fabric receives integers and performs no
rounding at all, which is what makes exact agreement between the Python reference and
the generated hardware achievable rather than approximate.

**A 40-bit accumulator.** The measured maximum across the held-out set needs 26 bits,
and the worst case with every input saturated works out to about 1.31e9, which needs
32 including the sign. Exact fit makes me uncomfortable and accumulator width is
close to free in fabric, so I declared 40 and verified roughly 19,800x headroom
against the observed maximum.

**A cycle counter in the fabric rather than quoting synthesis.** The 46 cycles from
HLS is an estimate of what the RTL will do, and timing from Python cannot see anything
that small. I added a pass-through counter to the block design so the latency on the
board would be a measurement instead of a quote from a report, and it is the reason
the 44 cycles above can be stated as measured. It sits beside the verified kernel
rather than inside it, so adding it did not require re-running synthesis or
co-simulation on the IP itself.

## Repository layout

```
notebooks/
  power_grid_classification.ipynb   original research: EDA, leakage analysis,
                                    feature importance, leave-one-relay-out
  model_exports.ipynb               feature re-derivation, consensus experiment,
                                    held-out evaluation, weight freeze
  hardware_replay.ipynb             the board run, with its printed output
models/
  lr_weights.npz                    frozen coefficients, scaler parameters,
                                    PA:Z cap, feature order, vote threshold
  holdout_vectors.npz               held-out feature matrices and expected
                                    outputs, for hardware replay
python/
  lr_inference.py                   integer-only reference implementation
  test_lr.py                        pytest suite for the reference
  make_figures.py                   regenerates figures 8 and 9
  board_replay.py                   builds the 15,494 test buffers and expected
                                    bits, then replays them on the board
hls/
  lr_consensus.cpp                  the kernel: 4 dot products plus an OR gate
  lr_weights.h                      generated from lr_weights.npz, not hand-edited
  lr_tb.cpp                         C testbench, exact-match pass criterion
  test_vectors.txt                  100 training snapshots, 50 per class
  run_hls.tcl                       csim, synthesis, cosim, IP export
vivado/
  build_bd.tcl                      block design, synthesis, implementation,
                                    and bitstream in one batch run
  src/stream_timer.v                cycle counter on the two AXI-Stream links
  output/                           design_1.bit and design_1.hwh for PYNQ,
                                    plus timing and utilization reports
figures/                            generated plots
data/
  power_system_combined.csv         not tracked, see Data below
```

## Data

Mississippi State University and Oak Ridge National Laboratory Power System Attack
Dataset, originally fifteen CSV files of roughly 5,000 rows each. The combined file is
78,377 rows by 130 columns and is not tracked in this repository because of its size.

Source: https://www.kaggle.com/datasets/bachirbarika/power-system/data

Concatenate the fifteen files from `binaryAllNaturalPlusNormalVsAttacks/` with a
`source_file` provenance column and save as `data/power_system_combined.csv`.

## Reproducing

```
pip install numpy pandas scikit-learn xgboost shap matplotlib pytest
jupyter lab notebooks/model_exports.ipynb
```

Run all cells in order. Every random seed is fixed at 42. The notebook asserts the
expected data shape, block structure, and group separation, so a mismatch fails
loudly rather than producing quietly wrong numbers.

To rebuild the hardware, run `vitis_hls -f run_hls.tcl` from inside `hls/` to export
the IP, install the PYNQ-Z2 board files through Vivado's XHub store, and then run
`vivado -mode batch -source build_bd.tcl` from inside `vivado/`. The script looks for
the board files where XHub installs them, so if they end up somewhere else, the
`board.repoPaths` line near the top of the script needs to point there instead.

To replay the holdout on a board running PYNQ 3.1, copy `models/`, `python/`, and
`vivado/output/` into one folder on the board and run `%run python/board_replay.py`
from a Jupyter notebook in that folder. It has to run from Jupyter rather than over
SSH, since loading an overlay needs root. The same script also runs on a regular
computer, where it skips the hardware half and prints only the reference numbers.

## Project status

Everything this project set out to build is complete. The model is frozen and
reproduces the scikit-learn decision function with a maximum error of 0.0 across all
61,976 held-out relay rows. The consensus rule was selected on training data,
committed, and then scored once on the holdout. The fixed-point formats were chosen
from measured ranges, and the integer reference passes a 12-test pytest suite. The HLS
kernel passed C simulation and C/RTL co-simulation on 100 of 100 vectors before being
exported as Vivado IP. That IP now runs on a Pynq-Z2 inside a block design built
entirely from a committed Tcl script, it matches the integer reference on all 15,494
held-out snapshots, and its latency is measured both in the fabric and end to end.

## Future work

The obvious next steps would each take around a month, so they are listed here rather
than built. Batching many snapshots into one DMA transfer would spread the software
overhead across all of them, which is where most of the 1.15 ms goes. Switching the
kernel to `ap_ctrl_none` would make it free-running and remove the start handshake
entirely, at the cost of re-verifying an artifact that is currently verified. Moving
the cap, standardization, and quantization into the fabric would take the ARM core out
of the data path. Finally, splitting the four classifiers across four boards that
exchange only their bits would test the deployment this architecture is actually
designed for.

## Limitations

Absolute performance is low. The best configuration reaches 0.5214 macro F1 against a
floor of 0.4124. The finding is not that this detector is accurate. It is that
relay-local detection has an information ceiling that model capacity does not fix, and
that a one-bit consensus rule is the cheapest way found here to push past it.

Other limitations carried from the research phase: labels are system-level and
inherited by all four relay views, so a remote relay is labeled Attack for a
disturbance it may barely see. The infinity cap quantile of 0.999 was chosen rather
than tuned. Results come from a single testbed topology. No hyperparameter tuning was
performed, deliberately, since tuning under a leaky protocol optimizes for the leak.

The hardware measurements come from one board and one run of the replay. The
end-to-end figure is driven from Python, which a deployed relay would not use in this
loop, so it describes this test setup rather than a production relay. All four
classifiers also share one chip here, so the four-bit network link between relays is
part of the architecture but not part of what was measured.
