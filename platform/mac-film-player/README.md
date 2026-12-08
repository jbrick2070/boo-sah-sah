# Experimental native film player

This is a local integration harness, not a Mac release. It combines the current `mac-film-integration` render graph and `mac-film-mesh` component with `mac-film-audio`'s streaming 360-second procedural synthesizer. It uses the audio presentation-time estimate to select film time; when the estimate is unavailable it holds the last known frame. The window labels the incomplete visual and audio state, and Command-T lists technology status in this player.

Build from the repository root:

```sh
./platform/mac-film-player/build.sh
open "platform/mac-film-player/.build/Boo Sah Sah Experimental.app"
```

The app's generated `asset-root.txt` points to this checkout's existing assets instead of copying them. This keeps the local build small, but it means the app is tied to this checkout and is not distributable. Rebuild if the checkout moves. The ad-hoc signature is only for local execution. The build compiles the current shared render-graph and mesh source, so subsequent changes to those dependencies are picked up on the next build.

The window has a pause/play button, seek slider, time display, Space for pause, Left/Right for five-second seeking, Command-Shift-M for mute, and Command-T for the technology report. These controls have not yet been manually verified on screen. The render target is capped at 1440p and the view requests 60 fps; neither its real presentation rate nor complete-film performance has been established.

A muted automation check can be run without changing system volume:

```sh
"platform/mac-film-player/.build/Boo Sah Sah Experimental.app/Contents/MacOS/FilmPlayer" --muted --verify
```

The incomplete partial ray-shadow path can be selected with `--ray-shadow`;
combine it with `--muted --verify` to request a seek to its supported interval
and report GPU completions, presentation callbacks and GPU frame times. It
affects only static orchid and cathedral direct lighting from 45 seconds
inclusive to 82 seconds exclusive; other geometry does not cast or receive
those shadows. It is off by default and falls back when setup is unavailable.

On the M6 with the screen locked, this check submitted 207 frames, observed 206 GPU command completions and 207 audio presentation estimates, confirmed pause held, then sought to 150 seconds and resumed. It observed **zero presented drawables**. Desktop automation reported the Mac was locked and could not unlock it; visible playback, onscreen controls, the Command-T sheet, and visual quality therefore remain unverified. The test does not establish 60 fps or audible sound.

The experimental background remains derived from the original Taipei raster preview outside the Shanghai river insert, sanctuary, Shenzhen and dawn fallback intervals, where it uses a neutral slate placeholder with far depth. The 295–301 second orbital insert uses a Metal translation of the original screen-space station, Earth and stars, but has not been compared against a Windows capture. Original backgrounds and occluding environment geometry for the placeholder intervals remain unported. The shared graph uses the full-film camera and only selected mesh assets; it is not the original seven-act renderer, and graphics, lighting, animated assets and cues are incomplete. Neural caustics are not dispatched during placeholder or orbital intervals. Audio is the procedural score, not the four bundled soundtrack tracks or custom-track behavior. The clock is an estimate without acoustic loopback validation or proven A/V synchronization. Full-scene ray tracing, path tracing, particles, director inference, codec and clean-texture probes are not integrated into this player. See `mac-film-integration`, `mac-film-mesh` and `mac-film-audio` for their own current scope and checks.
