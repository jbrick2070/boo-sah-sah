# Metal particle simulation probe

Run `bash platform/mac-particle-probe/run.sh` with Xcode's Metal toolchain.
The test builds into a temporary directory and removes it on exit.

The Metal kernel transcribes the film's CUDA PTX in
`src/render/live_accelerators.cpp`: seeded Taipei rain and sanctuary pollen,
the Particle Mutiny helix-to-torus morph, and the 16-step curl and orchid
swirl integration. Like the original kernel, it derives the particle state
from the requested sample time and seed on each dispatch; it does not carry
particle state across frames.

The test dispatches both 65,536 and 262,144 particles for each mode at three
film times using the original Family edition's cue-derived kernel seeds, with
0, 1, 8 and 16 substeps and three test reveal weights. Every GPU
particle is checked for finite state and valid age and ground bounds. For 513
indices per dispatch, all eight fields are compared to a separately written
scalar CPU transcription of the PTX equations, with a maximum permitted
absolute error of 0.003. A repeated maximum-size dispatch must match all
output bytes. This covers 196,992 CPU/GPU field comparisons in 48 dispatches.

On the M6, the maximum observed CPU/GPU difference was 0.0000098 and the
repeat was bit-identical. Six single 16-substep GPU dispatches measured a
median of 0.090 ms for 65,536 particles and 0.332 ms for 262,144 particles;
the six-run maximums were 0.091 ms and 1.975 ms respectively.
These timings cover only the compute dispatch, not particle drawing, data
transfer, full-scene frame time, or sustained thermal behavior.

This is a numerical and compute probe, not integrated film particles. The CPU
reference is independently transcribed from the authored PTX; it is not a
capture from the Windows CUDA runtime, and CUDA's approximate trigonometry may
differ from Metal. Compare against actual Windows GPU output and verify the
original rendering, cue transitions, and image quality before claiming parity.
Apple documents [dispatching compute work on the GPU](https://developer.apple.com/documentation/metal/performing-calculations-on-a-gpu).
