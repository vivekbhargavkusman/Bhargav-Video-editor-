# Bhargav Video Editor: Roadmap

**Offline Video Editor & Tutorial Studio**

Last update: 29 December 2026 (app version 0.5.0)

- **Platforms:** Windows 10+ (x64), Android 7+ (arm64 first), iOS (arm64, in Stage 3)
- **Stack:** C++23 engine, Flutter + Dart UI, Dart FFI over a stable C ABI, FFmpeg
- **Policy:** offline-first. No cloud, no account, no telemetry, no automatic update checks

`[x]` = in the app's code. `[ ]` = still to do.

**Goal:** a person can record or import media, edit it on Windows or a phone, clean up the audio, make a tutorial, save the project safely and export a playable video, without a cloud account or an internet connection.

| Stage | What it delivers |
|---|---|
| 1 | A dependable editor (MVP) |
| 2 | Audio Studio, recording and Tutorial Studio |
| 3 | Professional finishing, optional AI tools, iOS and release |

---

## Fixed decisions

These stay as they are in every stage.

1. **UI design.** The current dark editor: project name, quality and Export on top; preview; play, time, undo and redo; a scrolling timeline with a centre playhead; tools at the bottom. New features go into this toolbar and its bottom panels. All app text is in English. Tablets use the same design with larger touch areas.
2. **Small app size.** Preview uses the device's own player through `video_player` (MediaKit was removed, about 40 MB smaller). One APK per CPU type. Only one FFmpeg in the app. AI models are never inside the base app.
3. **Advanced AI is a separate download** from inside the app, only for those who want it.

Where this differs from the original technical plan:

| Original plan | This roadmap | Why |
|---|---|---|
| Multi-panel desktop workspace | Same design on Windows and phone | UI design stays |
| Own native preview texture bridge | `video_player`; own bridge only if effects cannot be previewed otherwise | App size |
| CMake + Ninja build | Flutter build hooks (working now); CMake only if a library needs it | Already in place |
| iOS from the first phase | iOS in Stage 3 | Needs a Mac, an Apple developer account and an iPhone |
| AI models installed from a separate package | Download inside the app, or install from a file | Easier for users |
| No network at all | Network only when the user taps Download for an AI tool | Needed for the line above |
| Releases numbered v0.1 to v1.0 | Three stages; the app is at 0.5.0 and Stage 3 ends at 1.0 | Simpler to follow |

---

## Stage 1: Editor foundation (MVP)

### Done in 0.5.0

- [x] Flutter app for Windows and Android, built by GitHub Actions
- [x] C++23 engine called through Dart FFI
- [x] Video import, preview, play, seek, thumbnails
- [x] Timeline with one video track: split, trim handles, delete, reorder, undo and redo
- [x] Project auto-save and reopen, new project
- [x] MP4 export (H.264 and AAC), 720p and 1080p, 16:9 and 9:16, progress and cancel
- [x] Speed 0.25x to 4x (pitch kept), freeze frame
- [x] Clip volume, sound fade in and out, background music with auto ducking
- [x] Noise reduction, volume normalize, silence cut
- [x] Optional proxy preview for 4 GB RAM devices
- [x] Dark editor layout, English text
- [x] Export saves on an Android phone

### To do, in this order

- [ ] Check on the phone that saved videos play; test on Windows
- [ ] Fixed release signing key, so a new APK installs over the old one
- [ ] App name on the phone: "Bhargav Video Editor"
- [ ] Store timeline time as integer ticks with rational time bases, not decimal seconds (before multi-track)
- [ ] Versioned project file (`.vexproj`) with SQLite; relink missing media; recovery snapshots; optional copy of media into the project
- [ ] Import still images and audio files as clips; media bin with details and thumbnails
- [ ] Multi-track timeline (video and audio), snap to clip edges and playhead
- [ ] Frame-by-frame stepping
- [ ] Audio waveform
- [ ] Basic noise gate
- [ ] Export: 480p; 24, 25, 30 and 60 FPS; quality presets; export log
- [ ] Cache size limit, a "clear storage" button, proxy resolution setting and low-memory mode
- [ ] Measure RAM, CPU, GPU, battery and heat on a low-end phone and PC
- [ ] Test media set (see Testing) and Flutter widget tests

### Stage 1 is complete when

This works repeatedly, **with the internet off**, on the weakest supported PC and phone:

1. Open the app and start a new project.
2. Import a video and an audio file.
3. Preview and seek.
4. Put both on the timeline.
5. Split and trim.
6. Adjust the sound and apply the noise gate.
7. Save, close the app, open it again: nothing has changed.
8. Export an MP4.
9. Check its duration, resolution, frame rate, sound and playback.
10. Check the multi-track timeline on Windows. On the phone, check touch control, reopening after the system closes the app, and storage permissions.

Also: unsupported or damaged files are reported clearly; missing media is reported and can be relinked; long videos are never loaded whole into RAM; clearing the cache never deletes source media; cancelling an export does not damage the project.

---

## Stage 2: Audio Studio, recording and Tutorial Studio

### Audio Studio

- [ ] Extract audio from video
- [ ] Multi-track mixing: trim, split, move, mute, solo
- [ ] Gain and normalization per track
- [ ] Speed change with a choice to keep the pitch or not
- [ ] Voice-over recording with several takes; microphone choice and level meter
- [ ] Audio and video sync, waveform cache
- [ ] Handle calls, headphone changes, permissions and background limits on phones

### Noise remover (no AI)

- [ ] Level 1: noise gate or expander, high-pass and low-pass, mains hum, static noise, clip gain
- [ ] Level 2: noise profile from a noise-only sample, spectral (FFT/Wiener) reduction, de-click, de-clip, de-reverb, voice clarity, preview before applying, never changes the source

### Screen and camera recording

- [ ] Windows: screen, window or region (Windows.Graphics.Capture); microphone and system audio (WASAPI); camera (Media Foundation)
- [ ] Android: screen (MediaProjection, with the consent prompt and notification); microphone; other apps' audio only where Android and that app allow it; camera (CameraX)
- [ ] Webcam overlay; pause, resume, stop; timer; level meters
- [ ] Choice of resolution and frame rate; separate tracks where the system provides them; add the recording to the project
- [ ] Permission and capability checks: unavailable features are reported, never shown as dead buttons
- [ ] Never hide the system's recording indicator or consent screen, and never record in the background without the user knowing

### Tutorial Studio

- [x] Freeze frame
- [ ] Cursor highlight, click animation and magnifier (Windows); tap markers (phone)
- [ ] Automatic and manual zoom, pan, keyframes
- [ ] Spotlight and dimmed background; blur or mosaic for private information
- [ ] Arrows, circles, rectangles, highlighter, numbered steps, labels, callouts
- [ ] Hindi and English text, animated text and shapes, lower thirds, stickers, timer
- [ ] Intro, outro, chapter markers, tutorial presets
- [ ] Keystroke display (Windows only, switched on by the user)

### Camera Studio (no AI)

- [ ] Camera selection and live preview
- [ ] Picture-in-picture, round facecam mask, border and shadow, split screen
- [ ] Green or blue screen (chroma key) with a colour or image behind

**Preview rule:** text, shapes and zoom are drawn by Flutter over the video in the preview, and rendered by the C++ engine and FFmpeg at export. Both read the same project data, so the app stays small and the two match.

### Stage 2 is complete when

- Audio plays without clicks or dropouts, audio work never freezes the screen, and its CPU and memory cost is measured.
- Noise reduction can be previewed and adjusted without changing the source.
- Every capture path is tested and documented per platform; tracks stay in sync.
- Unplugging a device, pausing the app or removing a permission never crashes the app or corrupts a project.
- Tutorial elements stay in place after timeline edits, and preview matches export.

---

## Stage 3: Professional finishing, AI tools, iOS and release

### Advanced editing

- [ ] Ripple delete and ripple insert
- [ ] Crop, rotate, scale, position
- [ ] Transitions, keyframes, blend modes, speed curves, reverse
- [ ] Color correction, white balance, HSL, LUTs, vignette
- [ ] EQ, compressor, voice changer, beat markers
- [ ] Manual captions and SRT, markers and chapters, templates
- [ ] Scene detection, stabilization, lens correction
- [ ] Keyboard shortcuts, accessibility, first-time guide

### Export Studio

- [ ] MKV and 4K (4K export does not add detail that the source lacks)
- [ ] Bitrate and advanced controls
- [ ] Hardware encoding once verified, with software encoding as fallback
- [ ] Recovery after a failed export

### AI tools (optional downloads)

How it works:

- An **AI Tools** screen lists each tool with its size, **Download** and **Delete**.
- Only model files are downloaded. The code that runs them is part of the app, because Google Play does not allow apps to download code such as `.so` files from elsewhere.
- Downloads happen only when the user taps Download (for example from this project's GitHub Releases), are verified with a checksum, and can also be installed from a file.
- Android needs the Internet permission for this. Editing itself stays offline.
- Everything runs on the device, with a CPU fallback, a choice of model size and a clear warning on weak devices. A missing or failed model never breaks normal editing.

Tools:

- [ ] Auto captions (whisper.cpp): word highlight, SRT, cut video by editing the text. Model sizes: tiny 75 MiB, base 142 MiB, small 466 MiB (smaller quantized versions: 31, 57 and 181 MiB)
- [ ] Background removal, blur and replacement
- [ ] AI noise suppression, speech isolation, voice enhancement (try RNNoise first; measure CPU, delay, artifacts and memory before it is on by default)

Check feasibility before promising (they may not run well on a phone):

- [ ] Object remover, AI cutout, motion tracking
- [ ] AI image and text-to-video
- [ ] Voice cloning (only with the speaker's permission) and lip-sync

### iOS version

- [ ] Build on macOS with Xcode; needs an Apple developer account and an iPhone for testing
- [ ] File import through the document picker
- [ ] Capture through ReplayKit and AVFoundation, within what iOS allows
- [ ] TestFlight, then the App Store

### Release

- [ ] Windows installer and uninstaller, signed; Android App Bundle
- [ ] Own FFmpeg build with only what the app uses: smaller, no network protocols, clear licence
- [ ] Licence and codec review; `THIRD_PARTY_NOTICES.md`; list of all dependencies with versions
- [ ] Manual update package, crash recovery, diagnostics
- [ ] Security, compatibility and performance testing; user guide and release notes

### Stage 3 is complete when (version 1.0)

- Every effect is saved in the project, undo works for it, and older projects still open.
- Each AI model is optional, works offline after download, and has its licence, size, memory use and speed documented.
- Install, update and uninstall work on Windows, Android and iOS; the offline and regression tests pass on all three.
- The licence review is signed off and release builds can be reproduced from the instructions.

---

## Rules for every stage

### Technology

| Area | Choice |
|---|---|
| UI | Flutter + Dart, for all screens |
| Engine | C++23: project model, timeline math, media pipeline, audio DSP, export |
| Dart to C++ | Stable C ABI through Dart FFI (`ffigen` when bindings grow) |
| Media | One FFmpeg (libavfilter, libswscale, libswresample); today through `ffmpeg_kit_flutter_new` |
| Preview | `video_player` (Windows: `video_player_win`), proxies for weak devices |
| Audio input and output | WASAPI (Windows), Oboe/AAudio (Android), AVAudioSession and AVAudioEngine (iOS) |
| Platform code | C++ (Windows), Kotlin or Java (Android), Swift or Objective-C++ (iOS) |
| Compilers | MSVC x64, Android NDK Clang, Apple Clang |
| Project data | SQLite (from Stage 1's project file work) |
| AI runtime | ONNX Runtime or a smaller one; decide by size and speed |
| Tests | Native tests (GoogleTest when they grow) and Flutter tests |

### Architecture

- Dart holds screens and user input. C++ holds media and timeline logic. Plugins handle permissions, file pickers and capture.
- Across the C ABI: fixed-width types, plain structs, opaque handles with matching release functions. No C++ classes, containers or exceptions. UTF-8 strings with clear buffer ownership.
- Long work is asynchronous and can be cancelled. The UI thread never decodes, exports or waits. Full-resolution frames never pass through Dart.
- The real-time audio thread does no disk access, allocation or long locking.
- Handle app pause and resume, rotation, audio interruptions, removed permissions, GPU loss and the system closing the app.
- Version the C ABI and the project format separately, with compatibility tests.
- When the engine grows, split it into `core`, `project`, `media`, `render`, `audio`, `tutorial`, `export`, `storage` and per-platform folders.

### Media timing

- Keep each source's time base and timestamps; store audio positions in sample frames.
- Handle variable frame rate, rotation, non-square pixels, missing timestamps and streams that start at different times.

### Project safety

- Atomic save, autosave, recovery, schema migration with a backup first.
- Store media locations in a portable way (relative paths, Windows paths, Android content URIs, iOS bookmarks).
- Never overwrite source media. Never drop unsupported features silently. Warn before overwriting files.
- Planned project folder: `.vexproj`, `project.sqlite`, `autosave/`, `proxies/`, `thumbnails/`, `waveforms/`, `cache/`, `exports/`.
- The project stores: schema and app version, frame rate and canvas size, tracks and clips, effects and keyframes, media locations and details, proxy settings, markers and captions, audio mix, revision and save time.

### Memory targets (planning goals, not measured)

| RAM | Intended work |
|---|---|
| 4 GB | Basic editing with proxies |
| 8 GB | Regular 1080p editing |
| 16 GB | Complex 1080p and some 4K |
| 32 GB | Larger 4K projects |

Use bounded queues, limit parallel jobs, size-limit caches, measure peak memory, and watch heat and battery on phones.

### Offline and privacy

- No cloud processing or storage, no online AI, no API keys, no sign-in, no subscription gate.
- Editing, recording, opening projects and exporting all work with the internet off.
- No automatic network requests or telemetry. Updates are installed by the user.
- No fonts, templates or plugins fetched from the internet while running. AI models are fetched only on the user's tap.
- Tell the user when a feature needs a permission, device, codec or GPU.

### Testing

- Test files: H.264/AAC MP4, multi-stream MKV, variable and unusual frame rates, rotated video, different audio rates and layouts, multiple audio tracks, screen recordings, long, corrupt and truncated files, very long and non-English file names, missing media. Record each test file's source, licence, checksum and how to make it again.
- Layers: unit, integration (FFmpeg, capture, export), regression, performance, reliability (crash, cancel, disk full), compatibility, offline.

### Security

- Treat media and project files as untrusted. Validate paths and sizes. Keep dependencies updated.
- Pass arguments as lists, never as shell text built from file names. Keep logs small and free of private paths.

### Licences (not legal advice)

- The app now ships a GPL build of FFmpeg (it includes x264), so GPL duties apply when the APK is shared.
- Review Flutter and Dart packages, native plugins, FFmpeg, SQLite, RNNoise (BSD-3-Clause), ONNX Runtime, every model, and H.264/AAC patents before release.

### Build

- Pin Flutter, compiler, SDK and FFmpeg versions. Keep Debug and Release builds working and run tests before packaging.
- Test on real devices and a clean Windows machine. No app-owned auto-updater.
- Promise no app size before measuring the real packages.

### Not planned

Cloud editing or rendering, online AI, mandatory accounts, a browser version, or a promise that every codec, GPU and 4K workflow works on every device.

---

## References

- Flutter: [supported platforms](https://docs.flutter.dev/reference/supported-platforms), [native interop](https://docs.flutter.dev/interop), [Dart FFI](https://docs.flutter.dev/interop/bind-native-code), [plugins](https://docs.flutter.dev/packages-and-plugins/developing-packages)
- FFmpeg: [documentation](https://ffmpeg.org/documentation.html), [legal](https://ffmpeg.org/legal.html)
- Windows: [screen capture](https://learn.microsoft.com/en-us/windows/apps/develop/media-authoring-processing/screen-capture), [Media Foundation capture](https://learn.microsoft.com/en-us/windows/win32/medfound/audio-video-capture-in-media-foundation), [WASAPI](https://learn.microsoft.com/en-us/windows/desktop/coreaudio/wasapi), [WASAPI loopback](https://learn.microsoft.com/en-us/windows/win32/coreaudio/loopback-recording)
- Android: [MediaProjection](https://developer.android.com/reference/android/media/projection/MediaProjection), [CameraX](https://developer.android.com/media/camera/camerax), [foreground service types](https://developer.android.com/develop/background-work/services/fgs/service-types), [playback capture](https://developer.android.com/reference/android/media/AudioPlaybackCaptureConfiguration)
- iOS: [ReplayKit](https://developer.apple.com/documentation/replaykit), [AVFoundation capture](https://developer.apple.com/documentation/avfoundation/capture-setup), [AVAudioSession](https://developer.apple.com/documentation/avfaudio/avaudiosession)
- AI and storage: [whisper.cpp models](https://huggingface.co/ggerganov/whisper.cpp), [RNNoise](https://github.com/xiph/rnnoise), [ONNX Runtime](https://onnxruntime.ai/docs/), [SQLite licence](https://www.sqlite.org/copyright.html)
- Google Play: [Device and Network Abuse policy](https://support.google.com/googleplay/android-developer/answer/9888379)
