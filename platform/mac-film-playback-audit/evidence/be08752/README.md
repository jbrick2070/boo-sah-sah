# Actual player audit, 8 December 2026

The isolated instrumented player at revision `be087528a080b3eed61c7c2644e586a55369999d` was run on the active M6 with the default experimental graph, muted audio, source shaders/ray/path/codec off, and a 1920×1080 drawable. The prior test player was closed and other task agents paused GPU work. This establishes neither 1440p performance nor the absence of all external contention. It is not the completed film renderer.

Both checks **failed** the audit's strict requirement that every submitted drawable return a nonzero presentation timestamp. In each run the first two submitted drawables (IDs 0 and 1) returned zero. All submitted GPU commands completed, no drawable callbacks were missing, and all scripted control actions reported success. Their cause is under investigation; the checks have not been relaxed.

The uninterrupted run presented 21,600 of 21,602 submitted frames in 360.008 seconds: 59.982 fps, 16.667 ms p95 and p99 presentation intervals, a 50.001 ms maximum gap, and 14.593 ms GPU p95. The renderer reports a 48 kHz audio output device and no audio underrun or decode failure; samples are software timing evidence, not proof of audible output or acoustic sync. Visual parity, full effects, exact startup presentation, sustained 1440p and actual source/ray/path playback remain unverified.

`controls-report.json` and `full-report.json` are the unmodified analyzer results. Their matching provenance and gzip-compressed raw traces preserve the evidence while limiting disk use. The trace has audio-device identifiers and timing data; it contains no soundtrack samples or video. The temporary audit windows closed after each run.
