# Film comparison: fresh

Repository revision: `8a57f09b2fac77d8f8af481e6286b943c1f7d00b`. Source state: renderer inputs clean at recorded revision; experimental offscreen defaults; director pilot and codec views off.

Windows 1440p raster references were downsampled to 640×360; Mac frames were rendered at 640×360. Capture binary provenance, antialiasing, lighting, director and effects are not fully matched. RGB errors are triage signals, not perceptual scores or proof of parity.

Contact sheet rows follow ascending time; columns are Windows, Mac, and 3× amplified absolute RGB difference.

![Windows, Mac and amplified difference](contact.png)

| Time | RGB MAE | RGB RMSE | 95th percentile channel error | Pixels with any channel >32 | Largest 160×120 tiles by MAE (top-left x,y) |
|---:|---:|---:|---:|---:|:---|
| 1:26 | 19.50 | 29.36 | 66 | 20.1% | (160,240) 29.7, (320,240) 28.1, (480,240) 27.7 |
| 1:45 | 69.15 | 93.98 | 185 | 64.7% | (0,240) 148.5, (160,240) 138.0, (320,240) 116.5 |
| 2:28 | 44.29 | 63.80 | 137 | 56.5% | (0,240) 76.9, (160,240) 69.1, (480,120) 59.0 |
| 2:34 | 56.65 | 71.32 | 138 | 75.6% | (320,240) 82.9, (160,120) 82.2, (480,120) 73.9 |
| 2:55 | 28.11 | 40.14 | 87 | 50.2% | (480,0) 55.4, (480,120) 49.6, (320,0) 33.4 |
| 3:16 | 21.18 | 33.47 | 76 | 25.9% | (320,240) 36.1, (160,120) 35.8, (320,120) 35.1 |
| 4:10 | 31.32 | 45.90 | 111 | 40.5% | (320,0) 45.0, (320,120) 43.6, (160,120) 38.3 |

By whole-frame RGB MAE (higher indicates a larger measured pixel difference, not necessarily greater perceptual importance): 1:45 (69.15), 2:34 (56.65), 2:28 (44.29), 4:10 (31.32), 2:55 (28.11), 3:16 (21.18), 1:26 (19.50).

Tile coordinates start at the top left. Each tile is 160×120 pixels; its score is mean absolute RGB difference in 8-bit sRGB code values. Full input paths, SHA-256 hashes, tile error shares and provenance notes are in `metrics.json`.
