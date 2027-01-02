// Editing engine of Bhargav Video Editor (C++23).
//
// The engine decides what FFmpeg has to do and the Flutter app only runs the
// commands it returns. The interface is plain C so that Dart FFI can call it.
#pragma once

#include <stdint.h>

#if defined(_WIN32)
#define BVE_API extern "C" __declspec(dllexport)
#else
#define BVE_API extern "C" __attribute__((visibility("default"), used))
#endif

// One clip of the timeline. All times are in seconds.
struct BveClip {
  double start;     // first second used from the source file
  double length;    // source seconds used (freeze frame: seconds it is held)
  double speed;     // 0.25 to 4, 1 is normal
  double volume;    // 0 to 2, 1 is unchanged
  double fade_in;   // audio fade in, as heard
  double fade_out;  // audio fade out, as heard
  double still;     // source time of a freeze frame, negative for video
  int32_t has_audio;
  int32_t no_picture;  // the source is sound only
};

struct BveRender {
  int32_t width;
  int32_t height;
  int32_t denoise;
  int32_t gate;  // silence faint sound between words
};

// A mark on the picture of one clip, shown from frame `first` to frame `last`
// of that clip (30 a second, both included). It is either a transparent PNG of
// the output picture size that is laid over the clip, or, when `picture` is
// null, an area of the clip that is blurred.
struct BveMark {
  const char* picture;
  double blur;  // Gaussian sigma of the blur, in output pixels
  int32_t first;
  int32_t last;
  int32_t x;  // the blurred area in output pixels, all even numbers
  int32_t y;
  int32_t width;
  int32_t height;
};

// What happens to the joined video.
struct BveMix {
  double total;         // length of the whole video
  double music_volume;  // 0 to 2
  int32_t has_music;
  int32_t duck;       // lower the music while somebody speaks
  int32_t normalize;  // bring speech to a standard loudness
  int32_t faststart;  // put the MP4 index first (needs a real output file)
};

// Argument lists are returned as NUL terminated strings stored back to back.
// These functions return the number of bytes needed, or a negative error code
// (-1 clip, -2 picture size, -3 mix, -4 file name, -5 value out of range,
// -6 internal, -7 mark). The bytes are written only if `cap` is large enough,
// so call once with cap = 0 to get the size.

// Number of 30 fps frames a clip becomes, or -1.
BVE_API int64_t bve_frame_count(const BveClip* clip);

// Renders one clip to an intermediate .mov file.
BVE_API int32_t bve_segment_args(const BveClip* clip, const BveRender* render,
                                 const char* input, const char* output,
                                 char* out, int32_t cap);

// Like bve_segment_args, with marks on the picture. Blurred areas are applied
// first, then the pictures are laid on top in the order given.
BVE_API int32_t bve_marked_segment_args(const BveClip* clip,
                                        const BveRender* render,
                                        const BveMark* marks, int32_t count,
                                        const char* input, const char* output,
                                        char* out, int32_t cap);

// Joins the rendered clips named in `list` and applies music and loudness.
// `music` is only read when mix->has_music is set.
BVE_API int32_t bve_finish_args(const BveMix* mix, const char* list,
                                const char* music, const char* output,
                                char* out, int32_t cap);

// Makes FFmpeg write the silent parts of a range into its log.
BVE_API int32_t bve_silence_args(const char* input, double start, double length,
                                 double noise_db, double min_silence,
                                 char* out, int32_t cap);

// Reads that log and returns the parts to keep as (start, end) source times.
// Returns the number of pairs or a negative error code, and writes at most
// `cap_pairs` pairs.
BVE_API int32_t bve_keep_ranges(const char* log, double start, double length,
                                double pad, double min_piece, double* out_pairs,
                                int32_t cap_pairs);

// Makes a small copy of a video for a smooth preview on weak devices.
BVE_API int32_t bve_proxy_args(const char* input, const char* output, char* out,
                               int32_t cap);

// Copies a finished video to where the user wants it, without re-encoding.
// The output may be Android shared storage ("saf:"), which cannot be read
// back while it is written, so the MP4 index is left at the end of the file.
BVE_API int32_t bve_copy_args(const char* input, const char* output, char* out,
                              int32_t cap);

// Saves one small picture of a video for the timeline.
BVE_API int32_t bve_thumbnail_args(const char* input, double time,
                                   int32_t height, const char* output,
                                   char* out, int32_t cap);
