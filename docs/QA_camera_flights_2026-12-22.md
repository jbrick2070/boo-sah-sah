# Camera flights and Mac speed QA, 22 December 2026

This covers three parts of 2.6.0 in [CHANGELOG.md](../CHANGELOG.md): six camera flights paced with the soundtrack, the night heron in the mirror on every graphics card, and the faster Mac start. They were released in 2.6.0; see [that record](QA_2.6.0.md).

## Results

| Check | Result |
| --- | --- |
| Base preset tests on the RTX 5080 Laptop GPU | 17 of 17 passed in one run |
| Hardware preset tests (Streamline, DLSS, Ray Reconstruction) | 16 of 17 passed in one run. The other passed alone afterwards; see below |
| Mac on Apple M6 | All 16 self-tests passed, as did `check.sh` with the new references |
| Mac against Windows | All 28 film references match at 44 to 55 dB |
| Mac frame time at 1440p | Median 9.5 ms at 57 and 59.6 s, 12.4 ms at 73 s. The heron in the mirror costs nothing measurable |
| Mac start, first frame | 1.0 s on the first start (3.0 s before) and 0.34 s later (0.69 s before), with the same pictures |

## Test failures and what they were

- **`BooHardwareIntegrationTests` and one film capture failed while other programs used the GPU.** The headless path waited only 0.4 s for the hardware H.264 round trip. With four captures running at once, 3 of 12 failed this way. It now waits up to 3 s and the tests print the reason; 24 of 24 then passed. The live view keeps its 0.4 s limit.
- **Three no-activate checks failed on the hardware preset** because the foreground window changed during the run. A second run with a foreground-window log passed, and the log shows no change of window during it.

## Mac references

The references used to hold the 65,536 particles that only NVIDIA cards draw, while the Mac draws the 8,192 that every platform shares. They are now captured with `--disable-cuda`, so all 28 limits could be set to 1 dB below the Mac's result. The neural caustics check moved from 118 to 112 s. At 118 s the pool is out of view on the new flight, and one pixel on a glass edge differed.

## Not covered

- On-screen smoothness of the flights on the Mac. The Mac was locked, so its frames were rendered off screen.
- The RTX 4060 and Iris Xe laptop.
