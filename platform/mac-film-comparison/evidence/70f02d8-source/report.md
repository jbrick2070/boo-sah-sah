# Film comparison: source

Repository revision: `70f02d842d561a3080a039dace57687ff533d6d7`. Source state: renderer inputs clean at recorded revision; source opaque, city and glass requested; scripted fresh-seek director and analytical audio; codec off.

Windows 1440p raster references were downsampled to 640×360; Mac frames were rendered at 640×360. Capture binary provenance, antialiasing, lighting, director and effects are not fully matched. RGB errors are triage signals, not perceptual scores or proof of parity.

Workflow input SHA-256 hashes are recorded in `metrics.json`.

Capture on Apple M6, Version 27.2.1 (Build 26B131): source opaque/city/glass/extended opt-in; city cache off; 640x360 offscreen. Director: scripted fallback, fresh seek for every frame; intentionally unavailable; no model inference; audio: analytical fallback; no live snapshot; codec: off. Source city is unavailable at 86s; the graph reports actual per-frame passes in `capture.json`.

Prebuilt shader SHA-256: `6f9963ef960ae735678797d09d57415cd2b69018bb19f76e557c2aaa099a48e8`; binding map SHA-256: `ed8f2f4a30e9883dbc58c610864d569459fba3771abde96c1cd9732803a81ef4`; compiled film library SHA-256: `10c70e08e43971cf551f5098758efc5adb29fefea327858d0ec26d083e571926`. supplied prebuilt artifact; hashes recorded; source correspondence not independently attested by capture. Comparing this result to older default captures also changes source revision and director inputs, so it does not isolate the effect of the source shaders.

Contact sheet rows follow ascending time; columns are Windows, Mac, and 3× amplified absolute RGB difference.

![Windows, Mac and amplified difference](contact.png)

| Time | RGB MAE | RGB RMSE | 95th percentile channel error | Pixels with any channel >32 | Largest 160×120 tiles by MAE (top-left x,y) |
|---:|---:|---:|---:|---:|:---|
| 1:26 | 15.64 | 22.56 | 49 | 14.2% | (0,240) 24.8, (160,240) 20.0, (320,240) 19.9 |
| 1:45 | 23.04 | 51.31 | 159 | 20.2% | (320,240) 58.8, (160,240) 42.4, (480,240) 38.9 |
| 2:28 | 12.12 | 22.22 | 51 | 15.9% | (480,240) 18.9, (480,120) 17.4, (320,0) 15.9 |
| 2:34 | 11.44 | 25.30 | 60 | 13.3% | (0,240) 32.3, (480,240) 25.2, (160,240) 14.8 |
| 2:55 | 6.18 | 13.78 | 24 | 5.3% | (160,120) 16.2, (160,240) 9.0, (320,120) 8.7 |
| 3:16 | 7.48 | 13.14 | 26 | 5.3% | (0,120) 12.5, (320,120) 11.2, (160,120) 10.4 |
| 4:10 | 20.26 | 31.41 | 73 | 19.6% | (0,0) 32.6, (0,120) 29.0, (320,0) 27.2 |

By whole-frame RGB MAE (higher indicates a larger measured pixel difference, not necessarily greater perceptual importance): 1:45 (23.04), 4:10 (20.26), 1:26 (15.64), 2:28 (12.12), 2:34 (11.44), 3:16 (7.48), 2:55 (6.18).

Tile coordinates start at the top left. Each tile is 160×120 pixels; its score is mean absolute RGB difference in 8-bit sRGB code values. Full input paths, SHA-256 hashes, tile error shares and provenance notes are in `metrics.json`.
