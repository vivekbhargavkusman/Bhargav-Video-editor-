#include "bve_core.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <expected>
#include <format>
#include <limits>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace {

enum class Error : int32_t {
  clip = -1,
  render = -2,
  mix = -3,
  path = -4,
  range = -5,
  internal = -6,
  mark = -7,
};

using Args = std::vector<std::string>;
using Result = std::expected<Args, Error>;

constexpr int kFps = 30;
constexpr int kSampleRate = 48000;
constexpr int kSamplesPerFrame = kSampleRate / kFps;
constexpr double kMaxSeconds = 24 * 60 * 60;
constexpr int32_t kMaxMarks = 200;  // on one clip

// Raw non-silent blips shorter than this are treated as part of the silence.
constexpr double kMinSound = 0.05;

// afftdn delays the sound by 1200 samples at 48 kHz: pad the end first and
// then drop the same amount from the start, so picture and sound stay in step.
constexpr std::string_view kDenoise =
    "apad=pad_len=1200,highpass=f=80,afftdn=nr=12:nf=-30,"
    "atrim=start_sample=1200,asetpts=PTS-STARTPTS,";

// Turns faint background sound down between words. agate adds no delay.
constexpr std::string_view kGate =
    "agate=threshold=0.015:ratio=4:attack=5:release=200,";

constexpr std::string_view kLoudness =
    "loudnorm=I=-16:TP=-1.5:LRA=11,aresample=48000";

constexpr std::string_view kStereo =
    "aformat=sample_fmts=fltp:channel_layouts=stereo";

bool present(const char* text) { return text != nullptr && *text != '\0'; }

bool in_range(double v, double low, double high) {
  return std::isfinite(v) && v >= low && v <= high;
}

bool valid(const BveClip& c) {
  return in_range(c.start, 0, kMaxSeconds) &&
         in_range(c.length, 0.001, kMaxSeconds) && in_range(c.speed, 0.25, 4) &&
         in_range(c.volume, 0, 2) && in_range(c.fade_in, 0, kMaxSeconds) &&
         in_range(c.fade_out, 0, kMaxSeconds) && std::isfinite(c.still) &&
         c.still <= kMaxSeconds;
}

bool valid(const BveRender& r) {
  const auto side = [](int32_t v) { return v >= 16 && v <= 4096 && v % 2 == 0; };
  return side(r.width) && side(r.height);
}

bool valid(const BveMark& m, const BveRender& r) {
  if (m.first < 0 || m.last < m.first) return false;
  if (m.picture != nullptr) return *m.picture != '\0';
  const bool even =
      m.x % 2 == 0 && m.y % 2 == 0 && m.width % 2 == 0 && m.height % 2 == 0;
  return even && in_range(m.blur, 0.5, 200) && m.x >= 0 && m.y >= 0 &&
         m.width >= 2 && m.height >= 2 && m.x <= r.width - m.width &&
         m.y <= r.height - m.height;
}

int64_t frames(const BveClip& c) {
  return std::max<int64_t>(1, std::llround(c.length / c.speed * kFps));
}

std::string seconds_text(double v) { return std::format("{:.3f}", v); }

// atempo sounds best between 0.5 and 2, so bigger changes are chained.
std::string tempo_filters(double speed) {
  std::string chain;
  for (; speed > 2.0; speed /= 2.0) chain += "atempo=2.0,";
  for (; speed < 0.5; speed *= 2.0) chain += "atempo=0.5,";
  if (std::abs(speed - 1.0) > 1e-9) {
    chain += std::format("atempo={:.6f},", speed);
  }
  return chain;
}

// Fits any picture into the output frame with black bars.
std::string fit_filters(const BveRender& r) {
  return std::format(
      "scale={0}:{1}:force_original_aspect_ratio=decrease:"
      "force_divisible_by=2:out_range=tv,"
      "pad={0}:{1}:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p",
      r.width, r.height);
}

std::string video_graph(const BveClip& c, const BveRender& r, int64_t count) {
  // Screen recordings have a variable frame rate, so the input is never cut by
  // time: fps makes it constant, tpad repeats the last picture as long as
  // needed and trim cuts exactly the wanted number of frames.
  constexpr std::string_view kSteady =
      "fps=30,tpad=stop_mode=clone:stop_duration=36000,"
      "trim=start=0,setpts=PTS-STARTPTS";
  if (c.no_picture) {
    return std::format(
        "color=c=black:s={}x{}:r=30,trim=end_frame={},setsar=1,"
        "format=yuv420p",
        r.width, r.height, count);
  }
  if (c.still >= 0) {
    return std::format(
        "[0:v:0]{},trim=end_frame=1,{},tpad=stop_mode=clone:stop={}", kSteady,
        fit_filters(r), count - 1);
  }
  return std::format("[0:v:0]setpts=PTS/{:.6f},{},trim=end_frame={},{}",
                     c.speed, kSteady, count, fit_filters(r));
}

// Ends the picture chain in the label [v], with the marks on the way. The PNG
// files are inputs 1, 2, ... in the order of `marks`.
std::string mark_graph(const std::string& chain,
                       std::span<const BveMark> marks) {
  if (marks.empty()) return chain + "[v];";
  std::string graph = chain + "[m0];";
  size_t done = 0;  // marks added so far; [m<done>] holds the picture
  const auto next = [&] {
    ++done;
    return done == marks.size() ? std::string("v") : std::format("m{}", done);
  };
  // Blurred areas first, so that arrows and text stay sharp. The blur itself
  // is switched on and off; putting an unchanged piece back changes nothing.
  for (const BveMark& m : marks) {
    if (m.picture != nullptr) continue;
    const size_t at = done;
    const std::string to = next();
    graph += std::format(
        "[m{0}]split[a{0}][b{0}];"
        "[b{0}]crop={1}:{2}:{3}:{4},"
        "gblur=sigma={5:.2f}:steps=3:enable='between(n,{6},{7})'[c{0}];"
        "[a{0}][c{0}]overlay={3}:{4}[{8}];",
        at, m.width, m.height, m.x, m.y, m.blur, m.first, m.last, to);
  }
  int input = 0;
  for (const BveMark& m : marks) {
    if (m.picture == nullptr) continue;
    ++input;
    const size_t at = done;
    const std::string to = next();
    graph += std::format(
        "[{0}:v]scale=out_color_matrix=bt709:out_range=tv,format=yuva420p"
        "[p{0}];"
        "[m{1}][p{0}]overlay=0:0:format=yuv420:enable='between(n,{2},{3})'"
        "[{4}];",
        input, at, m.first, m.last, to);
  }
  return graph;
}

std::string audio_graph(const BveClip& c, const BveRender& r, int64_t count) {
  const int64_t samples = count * kSamplesPerFrame;
  if (c.still >= 0 || !c.has_audio) {
    return std::format("anullsrc=r=48000:cl=stereo,atrim=end_sample={}[a]",
                       samples);
  }
  std::string graph = std::format(
      "[0:a:0]atrim=start=0,aresample=48000:async=1:first_pts=0,{},", kStereo);
  if (r.denoise) graph += kDenoise;
  if (r.gate) graph += kGate;
  graph += tempo_filters(c.speed);
  graph += std::format("volume={:.3f},apad,atrim=end_sample={}", c.volume,
                       samples);
  const double length = static_cast<double>(count) / kFps;
  if (const double fade = std::min(c.fade_in, length); fade >= 0.001) {
    graph += std::format(",afade=t=in:d={:.3f}", fade);
  }
  if (const double fade = std::min(c.fade_out, length); fade >= 0.001) {
    graph += std::format(",afade=t=out:st={:.3f}:d={:.3f}", length - fade, fade);
  }
  graph += "[a]";
  return graph;
}

Result segment_args(const BveClip& c, const BveRender& r,
                    std::span<const BveMark> marks, std::string_view input,
                    std::string_view output) {
  if (!valid(c)) return std::unexpected(Error::clip);
  if (!valid(r)) return std::unexpected(Error::render);
  for (const BveMark& m : marks) {
    if (!valid(m, r)) return std::unexpected(Error::mark);
  }
  const int64_t count = frames(c);
  const double seek = c.still >= 0 ? c.still : c.start;
  Args args{"-y",
              "-hide_banner",
              "-noaccurate_seek",
              "-ss",
              seconds_text(seek),
              "-i",
              std::string(input)};
  // A sound file can be cut exactly where wanted.
  if (c.no_picture) std::erase(args, "-noaccurate_seek");
  for (const BveMark& m : marks) {
    if (m.picture == nullptr) continue;
    // pattern_type none: a "%" in a folder name is not a number pattern.
    args.insert(args.end(), {"-f", "image2", "-pattern_type", "none", "-i",
                             std::string(m.picture)});
  }
  args.insert(
      args.end(),
      {"-filter_complex",
       mark_graph(video_graph(c, r, count), marks) + audio_graph(c, r, count),
       "-map",
       "[v]",
       "-map",
       "[a]",
       "-c:v",
       "libx264",
       "-preset",
       "veryfast",
       "-crf",
       "23",
       "-c:a",
       "pcm_s16le",  // lossless until the final step, no gaps at joins
       "-ar",
       "48000",
       std::string(output)});
  return args;
}

std::string mix_graph(const BveMix& m) {
  if (!m.has_music) {
    return m.normalize ? std::format("[0:a:0]{}[a]", kLoudness) : std::string();
  }
  // Loudness is applied to the voice alone, before the music joins it.
  std::string graph = "[0:a:0]";
  if (m.normalize) {
    graph += kLoudness;
    graph += ',';
  }
  const double fade = std::min(2.0, m.total / 2);
  graph += std::format(
      "{0}[voice];"
      "[1:a:0]aresample=48000,{0},volume={1:.3f},atrim=duration={2:.3f},"
      "afade=t=out:st={3:.3f}:d={4:.3f}[music];",
      kStereo, m.music_volume, m.total, m.total - fade, fade);
  if (m.duck) {
    graph +=
        "[voice]asplit=2[main][key];"
        "[music][key]sidechaincompress="
        "threshold=0.02:ratio=8:attack=20:release=400[bed];"
        "[main][bed]";
  } else {
    graph += "[voice][music]";
  }
  graph +=
      "amix=inputs=2:duration=first:normalize=0,"
      "alimiter=limit=0.95:level=disabled,aresample=48000[a]";
  return graph;
}

Result finish_args(const BveMix& m, std::string_view list,
                   std::string_view music, std::string_view output) {
  if (!in_range(m.total, 0.001, kMaxSeconds) ||
      !in_range(m.music_volume, 0, 2)) {
    return std::unexpected(Error::mix);
  }
  Args args{"-y",    "-hide_banner", "-f", "concat",
            "-safe", "0",            "-i", std::string(list)};
  if (m.has_music) {
    // The music repeats until the video ends; atrim in the graph stops it.
    args.insert(args.end(),
                {"-stream_loop", "-1", "-i", std::string(music)});
  }
  const std::string graph = mix_graph(m);
  if (graph.empty()) {
    args.insert(args.end(), {"-map", "0:v:0", "-map", "0:a:0"});
  } else {
    args.insert(args.end(),
                {"-filter_complex", graph, "-map", "0:v:0", "-map", "[a]"});
  }
  args.insert(args.end(), {"-c:v", "copy", "-c:a", "aac", "-b:a", "192k"});
  if (m.faststart) args.insert(args.end(), {"-movflags", "+faststart"});
  args.emplace_back(output);
  return args;
}

Result silence_args(std::string_view input, double start, double length,
                    double noise_db, double min_silence) {
  if (!in_range(start, 0, kMaxSeconds) ||
      !in_range(length, 0.001, kMaxSeconds) || !in_range(noise_db, -90, 0) ||
      !in_range(min_silence, 0.05, 60)) {
    return std::unexpected(Error::range);
  }
  return Args{"-hide_banner",
              "-nostats",
              "-ss",
              seconds_text(start),
              "-t",
              seconds_text(length),
              "-i",
              std::string(input),
              "-map",
              "0:a:0",
              "-vn",
              "-af",
              std::format("aresample=async=1:first_pts=0,"
                          "silencedetect=noise={:.1f}dB:d={:.3f}",
                          noise_db, min_silence),
              "-f",
              "null",
              "-"};
}

Result proxy_args(std::string_view input, std::string_view output) {
  return Args{"-y",
              "-hide_banner",
              "-i",
              std::string(input),
              "-map",
              "0:v:0",
              "-map",
              "0:a:0?",
              "-vf",
              // Short side 540, never larger than the source, even numbers.
              "scale=w='if(gt(iw,ih),-2,trunc(min(540,iw)/2)*2)':"
              "h='if(gt(iw,ih),trunc(min(540,ih)/2)*2,-2)',"
              "fps=30,format=yuv420p",
              "-c:v",
              "libx264",
              "-preset",
              "ultrafast",
              "-crf",
              "28",
              "-g",
              "15",
              "-c:a",
              "aac",
              "-b:a",
              "96k",
              "-movflags",
              "+faststart",
              std::string(output)};
}

Result copy_args(std::string_view input, std::string_view output) {
  // No "+faststart" here: it has to read the output again, which Android
  // shared storage does not allow. The file would be left without its index
  // and no player could open it.
  return Args{"-y",   "-hide_banner", "-i",   std::string(input),
              "-map", "0",            "-c",   "copy",
              "-f",   "mp4",          std::string(output)};
}

Result thumbnail_args(std::string_view input, double time, int32_t height,
                      std::string_view output) {
  if (!in_range(time, 0, kMaxSeconds) || height < 16 || height > 720 ||
      height % 2 != 0) {
    return std::unexpected(Error::range);
  }
  return Args{"-y",
              "-hide_banner",
              "-noaccurate_seek",  // nearest key frame is enough and fast
              "-ss",
              seconds_text(time),
              "-i",
              std::string(input),
              "-map",
              "0:v:0",
              "-frames:v",
              "1",
              "-vf",
              std::format("scale=-2:{}", height),
              "-q:v",
              "5",
              std::string(output)};
}

// Parses the number at the start of `text`. Written by hand because
// std::from_chars for double is missing from the Android C++ library.
std::optional<double> parse_number(std::string_view text) {
  const auto digit = [&](size_t i) {
    return i < text.size() && text[i] >= '0' && text[i] <= '9';
  };
  size_t i = 0;
  while (i < text.size() && text[i] == ' ') ++i;
  double sign = 1;
  if (i < text.size() && (text[i] == '-' || text[i] == '+')) {
    sign = text[i++] == '-' ? -1 : 1;
  }
  double value = 0;
  bool any = false;
  for (; digit(i); ++i, any = true) value = value * 10 + (text[i] - '0');
  if (i < text.size() && text[i] == '.') {
    double scale = 0.1;
    for (++i; digit(i); ++i, any = true, scale /= 10) {
      value += (text[i] - '0') * scale;
    }
  }
  if (!any) return std::nullopt;
  if (i < text.size() && (text[i] == 'e' || text[i] == 'E')) {
    size_t j = i + 1;
    int direction = 1;
    if (j < text.size() && (text[j] == '-' || text[j] == '+')) {
      direction = text[j++] == '-' ? -1 : 1;
    }
    int exponent = 0;
    for (; digit(j) && exponent < 1000; ++j) {
      exponent = exponent * 10 + (text[j] - '0');
    }
    value *= std::pow(10.0, direction * exponent);
  }
  return sign * value;
}

struct Range {
  double begin;
  double end;
};

// The silent parts reported by silencedetect, relative to the range start.
std::vector<Range> silences(std::string_view log, double length) {
  constexpr std::string_view kBegin = "silence_start:";
  constexpr std::string_view kEnd = "silence_end:";
  std::vector<Range> found;
  double since = 0;  // where the current silence began
  bool quiet = false;
  for (size_t at = log.find("silence_"); at != std::string_view::npos;
       at = log.find("silence_", at + 1)) {
    const std::string_view rest = log.substr(at);
    if (rest.starts_with(kBegin)) {
      if (const auto begin = parse_number(rest.substr(kBegin.size()))) {
        since = *begin;
        quiet = true;
      }
    } else if (rest.starts_with(kEnd)) {
      if (const auto end = parse_number(rest.substr(kEnd.size()))) {
        found.push_back({quiet ? since : 0, *end});
      }
      quiet = false;
    }
  }
  if (quiet) found.push_back({since, length});  // silent until the very end
  return found;
}

std::vector<Range> keep_ranges(std::string_view log, double length, double pad,
                               double min_piece) {
  std::vector<Range> quiet = silences(log, length);
  std::ranges::sort(quiet, {}, &Range::begin);
  std::vector<Range> keep;
  double cursor = 0;
  const auto add_sound = [&](double begin, double end) {
    if (end - begin < kMinSound) return;
    begin = std::max(0.0, begin - pad);
    end = std::min(length, end + pad);
    if (!keep.empty() && begin <= keep.back().end) {
      keep.back().end = std::max(keep.back().end, end);
    } else {
      keep.push_back({begin, end});
    }
  };
  for (const Range& s : quiet) {
    add_sound(cursor, std::clamp(s.begin, 0.0, length));
    cursor = std::max(cursor, std::clamp(s.end, 0.0, length));
  }
  add_sound(cursor, length);
  std::erase_if(keep, [&](const Range& r) { return r.end - r.begin < min_piece; });
  return keep;
}

int32_t code(Error e) { return static_cast<int32_t>(e); }

// Copies the argument list into the caller's buffer as NUL terminated strings.
int32_t pack(const Result& result, char* out, int32_t cap) {
  if (!result) return code(result.error());
  size_t need = 0;
  for (const std::string& a : *result) need += a.size() + 1;
  if (need > static_cast<size_t>(std::numeric_limits<int32_t>::max())) {
    return code(Error::internal);
  }
  if (out != nullptr && cap > 0 && need <= static_cast<size_t>(cap)) {
    for (const std::string& a : *result) {
      std::memcpy(out, a.c_str(), a.size() + 1);
      out += a.size() + 1;
    }
  }
  return static_cast<int32_t>(need);
}

// C++ exceptions must never cross into Dart.
template <class Work>
int32_t guarded(Work work) noexcept {
  try {
    return work();
  } catch (...) {
    return code(Error::internal);
  }
}

}  // namespace

BVE_API int64_t bve_frame_count(const BveClip* clip) {
  return clip != nullptr && valid(*clip) ? frames(*clip) : -1;
}

BVE_API int32_t bve_segment_args(const BveClip* clip, const BveRender* render,
                                 const char* input, const char* output,
                                 char* out, int32_t cap) {
  return bve_marked_segment_args(clip, render, nullptr, 0, input, output, out,
                                 cap);
}

BVE_API int32_t bve_marked_segment_args(const BveClip* clip,
                                        const BveRender* render,
                                        const BveMark* marks, int32_t count,
                                        const char* input, const char* output,
                                        char* out, int32_t cap) {
  return guarded([&] {
    if (clip == nullptr) return code(Error::clip);
    if (render == nullptr) return code(Error::render);
    if (!present(input) || !present(output)) return code(Error::path);
    if (count < 0 || count > kMaxMarks || (count > 0 && marks == nullptr)) {
      return code(Error::mark);
    }
    const std::span<const BveMark> list(marks, static_cast<size_t>(count));
    return pack(segment_args(*clip, *render, list, input, output), out, cap);
  });
}

BVE_API int32_t bve_finish_args(const BveMix* mix, const char* list,
                                const char* music, const char* output,
                                char* out, int32_t cap) {
  return guarded([&] {
    if (mix == nullptr) return code(Error::mix);
    if (!present(list) || !present(output)) return code(Error::path);
    if (mix->has_music && !present(music)) return code(Error::path);
    return pack(finish_args(*mix, list, present(music) ? music : "", output),
                out, cap);
  });
}

BVE_API int32_t bve_silence_args(const char* input, double start, double length,
                                 double noise_db, double min_silence,
                                 char* out, int32_t cap) {
  return guarded([&] {
    if (!present(input)) return code(Error::path);
    return pack(silence_args(input, start, length, noise_db, min_silence), out,
                cap);
  });
}

BVE_API int32_t bve_keep_ranges(const char* log, double start, double length,
                                double pad, double min_piece, double* out_pairs,
                                int32_t cap_pairs) {
  return guarded([&] {
    if (log == nullptr) return code(Error::path);
    if (!in_range(start, 0, kMaxSeconds) ||
        !in_range(length, 0.001, kMaxSeconds) || !in_range(pad, 0, 10) ||
        !in_range(min_piece, 0, 10)) {
      return code(Error::range);
    }
    const std::vector<Range> keep = keep_ranges(log, length, pad, min_piece);
    const auto count = static_cast<int32_t>(keep.size());
    if (out_pairs != nullptr) {
      for (int32_t i = 0; i < std::min(count, cap_pairs); ++i) {
        out_pairs[2 * i] = start + keep[static_cast<size_t>(i)].begin;
        out_pairs[2 * i + 1] = start + keep[static_cast<size_t>(i)].end;
      }
    }
    return count;
  });
}

BVE_API int32_t bve_proxy_args(const char* input, const char* output, char* out,
                               int32_t cap) {
  return guarded([&] {
    if (!present(input) || !present(output)) return code(Error::path);
    return pack(proxy_args(input, output), out, cap);
  });
}

BVE_API int32_t bve_copy_args(const char* input, const char* output, char* out,
                              int32_t cap) {
  return guarded([&] {
    if (!present(input) || !present(output)) return code(Error::path);
    return pack(copy_args(input, output), out, cap);
  });
}

BVE_API int32_t bve_thumbnail_args(const char* input, double time,
                                   int32_t height, const char* output,
                                   char* out, int32_t cap) {
  return guarded([&] {
    if (!present(input) || !present(output)) return code(Error::path);
    return pack(thumbnail_args(input, time, height, output), out, cap);
  });
}
