# Motion blur, pool light and ground life QA, 22 December 2026

This covers "Motion, water and a living city floor" in [CHANGELOG.md](../CHANGELOG.md). It was released in 2.6.0; see [that record](QA_2.6.0.md).

## Results

| Check | Result |
| --- | --- |
| Base preset on the RTX 5080 Laptop GPU | 17 of 17 passed |
| Hardware preset (Streamline, DLSS, Ray Reconstruction) | 17 of 17 passed |
| Mac on Apple M6 | All 21 self-tests and `check.sh` passed |
| Mac against Windows, 28 still pictures | 44 to 55 dB |
| Mac against Windows, 3 moving pictures | 45 dB at 86 s, 54 dB at 236 s, 53 dB at 306 s |

## Mac frame time at 1440p

GPU median and 95th percentile of 120 consecutive frames, in ms. "Before" is the build with the new camera flights.

| Film time | Before | After |
| --- | --- | --- |
| 8 s | 8.50 / 9.26 | 9.20 / 9.94 |
| 60 s | 9.09 / 10.11 | 10.49 / 11.51 |
| 105 s | 12.86 / 13.85 | 14.39 / 15.39 |
| 143 s | 13.45 / 14.33 | 14.97 / 15.73 |
| 205 s | 12.89 / 13.60 | 14.38 / 15.08 |
| 225 s | 12.05 / 12.72 | 13.65 / 14.30 |
| 250 s | 12.38 / 13.11 | 13.20 / 13.92 |
| 284 s | 17.23 / 18.67 | 18.89 / 20.22 |
| 306 s | 11.66 / 12.49 | 13.42 / 14.16 |

Auto quality starts upscaling when the 95th percentile passes 14 ms. At 1440p, 105, 205, 225 and 306 s now cross that line. The blur first took 14 samples everywhere and cost about 1.05 ms. It now takes as many as the longest streak needs, about 0.55 ms, and the pictures differ by 51 to 52 dB.

## Tests that changed

- Tests that expect one exact picture however a moment was reached now run without blur. `FilmMotionBlur` and `--selftest-motion-blur` cover the blur itself.
- `--selftest-ray-lighting` and `--selftest-ray-split` had failed since the camera flights changed, because they expected the old view at 100 and 105 s. The first now needs cutout ray queries at one of its moments, not at each. The second no longer compares with saved values from the old view.

## Not covered

- On-screen smoothness on the Mac, which was locked. Frames were rendered off screen.
- The RTX 4060 and Iris Xe laptops.
