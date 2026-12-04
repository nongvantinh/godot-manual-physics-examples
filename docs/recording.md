# Recording the demonstrations

The recorder runs the actual scenes with scripted interactions. Each clip includes a short caption describing the operation being shown. The existing diagnostic panels report the simulation results.

## Requirements

- The custom Godot binary configured in `tools/local.env`.
- A graphical session with a working Godot renderer.
- FFmpeg and FFprobe with the libx264 encoder.

From the project directory:

```bash
tools/record_demos.sh all
tools/record_demos.sh fighting_game_rollback
tools/record_demos.sh trajectory_prediction --out=build/videos
```

Use `--seconds=2` to make a short capture test instead of the normal scripted sequence.

## Output

Each recording is a separate H.264 MP4 at 1600 × 900 and 24 FPS, with no audio and a size limit of 10,000,000 bytes. Output defaults to `build/videos/`. Temporary AVI files are removed after encoding. The logs remain beside the videos.

Godot Movie Maker mode uses a fixed capture frame rate. Simulation steps and diagnostics are real, but playback duration is not a measurement of wall-clock simulation throughput. Some sequences advance several ticks between rendered frames to show the relevant result. Use the benchmark harness for performance comparisons.

To share a video in a GitHub issue or pull request, drag the MP4 into the comment editor and check the preview before submitting. The tool does not upload or publish anything.

Generated videos are not committed to the repository.

## Published recordings

The [demo recordings release](https://github.com/nongvantinh/godot-manual-physics-examples/releases/tag/demo-recordings) contains all eight full captioned MP4s. The root README links to them through short animated excerpts stored in `docs/previews/`. All eight MP4s were decoded successfully with FFmpeg and reviewed using sampled frames across the recordings. The four recordings made using the Wayland fallback emitted two ObjectDB instance leak warnings on exit; the recorded physics lifecycle counters were balanced in all eight demos.
