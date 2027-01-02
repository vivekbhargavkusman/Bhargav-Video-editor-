// Unit tests of the engine. Build and run:
//   g++ -std=c++23 -Isrc tests/core_test.cpp src/bve_core.cpp -o core_test
//   ./core_test
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <string>
#include <string_view>
#include <vector>

#include "bve_core.hpp"

namespace {

int failures = 0;

#define CHECK(condition)                                            \
  do {                                                              \
    if (!(condition)) {                                             \
      std::printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #condition); \
      ++failures;                                                   \
    }                                                               \
  } while (0)

using Args = std::vector<std::string>;

// Calls an engine function twice (size, then data) and splits the result.
template <class Call>
Args args(Call call) {
  const int32_t need = call(nullptr, 0);
  if (need <= 0) return {};
  std::string buffer(static_cast<size_t>(need), '\0');
  CHECK(call(buffer.data(), need) == need);
  Args out;
  for (size_t at = 0; at < buffer.size(); at += out.back().size() + 1) {
    out.emplace_back(buffer.c_str() + at);
  }
  return out;
}

std::string after(const Args& a, std::string_view flag) {
  for (size_t i = 0; i + 1 < a.size(); ++i) {
    if (a[i] == flag) return a[i + 1];
  }
  return "";
}

bool has(const Args& a, std::string_view value) {
  return std::ranges::find(a, value) != a.end();
}

bool contains(const std::string& text, std::string_view part) {
  return text.contains(part);
}

BveClip clip(double start = 0, double length = 2, double speed = 1) {
  return {start, length, speed, 1, 0, 0, -1, 1, 0};
}

const BveRender hd{1280, 720, 0, 0};

Args segment(const BveClip& c, const BveRender& r = hd) {
  return args([&](char* out, int32_t cap) {
    return bve_segment_args(&c, &r, "in.mp4", "out.mov", out, cap);
  });
}

Args finish(const BveMix& m, const char* music = nullptr) {
  return args([&](char* out, int32_t cap) {
    return bve_finish_args(&m, "list.txt", music, "out.mp4", out, cap);
  });
}

void test_frame_count() {
  const BveClip normal = clip();
  CHECK(bve_frame_count(&normal) == 60);
  const BveClip fast = clip(0, 2, 4);
  CHECK(bve_frame_count(&fast) == 15);
  const BveClip slow = clip(0, 2, 0.25);
  CHECK(bve_frame_count(&slow) == 240);
  const BveClip tiny = clip(0, 0.001);
  CHECK(bve_frame_count(&tiny) == 1);
  const BveClip too_fast = clip(0, 2, 5);
  CHECK(bve_frame_count(&too_fast) == -1);
  const BveClip empty = clip(0, 0);
  CHECK(bve_frame_count(&empty) == -1);
  const BveClip broken = clip(std::nan(""), 2);
  CHECK(bve_frame_count(&broken) == -1);
  CHECK(bve_frame_count(nullptr) == -1);
}

void test_segment() {
  Args a = segment(clip(3.5, 2));
  CHECK(after(a, "-ss") == "3.500");
  CHECK(after(a, "-i") == "in.mp4");
  CHECK(a.back() == "out.mov");
  std::string graph = after(a, "-filter_complex");
  CHECK(contains(graph, "trim=end_frame=60"));
  CHECK(contains(graph, "atrim=end_sample=96000"));
  CHECK(!contains(graph, "atempo"));
  CHECK(!contains(graph, "afftdn"));
  CHECK(!contains(graph, "afade"));

  graph = after(segment(clip(0, 2, 4)), "-filter_complex");
  CHECK(contains(graph, "setpts=PTS/4.000000"));
  CHECK(contains(graph, "atempo=2.0,atempo=2.000000,"));
  graph = after(segment(clip(0, 2, 0.25)), "-filter_complex");
  CHECK(contains(graph, "atempo=0.5,atempo=0.500000,"));

  BveClip faded = clip();
  faded.volume = 1.5;
  faded.fade_in = 0.0001;  // too short to matter
  faded.fade_out = 30;     // longer than the clip
  graph = after(segment(faded), "-filter_complex");
  CHECK(contains(graph, "volume=1.500"));
  CHECK(!contains(graph, "afade=t=in"));
  CHECK(contains(graph, "afade=t=out:st=0.000:d=2.000"));

  BveRender clean = hd;
  clean.denoise = 1;
  CHECK(contains(after(segment(clip(), clean), "-filter_complex"), "afftdn"));
  CHECK(!contains(after(segment(clip(), clean), "-filter_complex"), "agate"));

  BveRender gated = hd;
  gated.gate = 1;
  CHECK(contains(after(segment(clip(), gated), "-filter_complex"), "agate"));

  BveClip sound = clip();
  sound.no_picture = 1;
  CHECK(contains(after(segment(sound), "-filter_complex"), "color=c=black"));
  CHECK(!has(segment(sound), "-noaccurate_seek"));
  CHECK(has(segment(clip()), "-noaccurate_seek"));

  BveClip silent = clip();
  silent.has_audio = 0;
  graph = after(segment(silent, clean), "-filter_complex");
  CHECK(contains(graph, "anullsrc"));
  CHECK(!contains(graph, "[0:a:0]"));

  BveClip freeze = clip(0, 2);
  freeze.still = 7.25;
  a = segment(freeze);
  CHECK(after(a, "-ss") == "7.250");
  graph = after(a, "-filter_complex");
  CHECK(contains(graph, "tpad=stop_mode=clone:stop=59"));
  CHECK(contains(graph, "anullsrc"));
}

Args marked(const BveClip& c, const std::vector<BveMark>& marks,
            const BveRender& r = hd) {
  return args([&](char* out, int32_t cap) {
    return bve_marked_segment_args(&c, &r, marks.data(),
                                   static_cast<int32_t>(marks.size()), "in.mp4",
                                   "out.mov", out, cap);
  });
}

BveMark picture_mark(const char* file, int32_t first, int32_t last) {
  return {file, 0, first, last, 0, 0, 0, 0};
}

BveMark blur_mark(int32_t x, int32_t y, int32_t width, int32_t height) {
  return {nullptr, 20, 0, 59, x, y, width, height};
}

void test_marks() {
  CHECK(marked(clip(), {}) == segment(clip()));

  const Args a = marked(clip(3, 2), {picture_mark("arrow.png", 15, 44),
                                     blur_mark(100, 60, 300, 200),
                                     picture_mark("text.png", 0, 59)});
  // The clip is input 0, the pictures follow in order. The seek stays on the
  // clip, and "%" in a folder name must not be read as a number pattern.
  std::vector<std::string> inputs;
  for (size_t i = 0; i + 1 < a.size(); ++i) {
    if (a[i] == "-i") inputs.push_back(a[i + 1]);
  }
  CHECK((inputs == std::vector<std::string>{"in.mp4", "arrow.png", "text.png"}));
  CHECK(after(a, "-ss") == "3.000");
  CHECK(after(a, "-pattern_type") == "none");
  const std::string graph = after(a, "-filter_complex");
  CHECK(contains(graph, "crop=300:200:100:60,gblur=sigma=20.00:steps=3:"
                        "enable='between(n,0,59)'"));
  CHECK(contains(graph, "overlay=0:0:format=yuv420:enable='between(n,15,44)'"));
  CHECK(contains(graph, "[m0]split[a0][b0]"));  // blur comes first
  CHECK(contains(graph, "[m1][p1]overlay"));    // then the arrow
  CHECK(contains(graph, "[m2][p2]overlay"));    // then the text
  CHECK(contains(graph, "enable='between(n,0,59)'[v];"));

  // Marks also go on a freeze frame and on the black picture of a sound clip.
  BveClip freeze = clip();
  freeze.still = 4;
  CHECK(contains(after(marked(freeze, {picture_mark("a.png", 0, 59)}),
                       "-filter_complex"),
                 "stop=59[m0];"));
  BveClip sound = clip();
  sound.no_picture = 1;
  CHECK(contains(after(marked(sound, {picture_mark("a.png", 0, 59)}),
                       "-filter_complex"),
                 "format=yuv420p[m0];"));

  const BveClip ok = clip();
  const auto refused = [&](const BveMark& m) {
    return bve_marked_segment_args(&ok, &hd, &m, 1, "a", "b", nullptr, 0) == -7;
  };
  CHECK(!refused(blur_mark(0, 0, 1280, 720)));
  CHECK(refused(blur_mark(1, 0, 20, 20)));       // odd number
  CHECK(refused(blur_mark(0, 0, 21, 20)));       // odd number
  CHECK(refused(blur_mark(-2, 0, 20, 20)));      // left of the picture
  CHECK(refused(blur_mark(1270, 0, 20, 20)));    // past the right edge
  CHECK(refused(blur_mark(0, 710, 20, 20)));     // past the bottom
  CHECK(refused(blur_mark(0, 0, 0, 20)));        // nothing to blur
  CHECK(refused(picture_mark("", 0, 1)));        // no file name
  CHECK(refused(picture_mark("a.png", -1, 1)));  // before the clip
  CHECK(refused(picture_mark("a.png", 2, 1)));   // ends before it starts
  BveMark weak = blur_mark(0, 0, 20, 20);
  weak.blur = 0;
  CHECK(refused(weak));
  weak.blur = std::nan("");
  CHECK(refused(weak));
  const BveMark one = picture_mark("a.png", 0, 1);
  CHECK(bve_marked_segment_args(&ok, &hd, &one, 201, "a", "b", nullptr, 0) ==
        -7);
  CHECK(bve_marked_segment_args(&ok, &hd, &one, -1, "a", "b", nullptr, 0) == -7);
  CHECK(bve_marked_segment_args(&ok, &hd, nullptr, 1, "a", "b", nullptr, 0) ==
        -7);
}

void test_errors() {
  const BveClip ok = clip();
  const BveClip bad = clip(0, 2, 9);
  const BveRender odd{1279, 720, 0, 0};
  CHECK(bve_segment_args(&bad, &hd, "a", "b", nullptr, 0) == -1);
  CHECK(bve_segment_args(&ok, &odd, "a", "b", nullptr, 0) == -2);
  CHECK(bve_segment_args(&ok, &hd, "", "b", nullptr, 0) == -4);
  CHECK(bve_segment_args(&ok, &hd, "a", nullptr, nullptr, 0) == -4);

  // A buffer that is too small is left alone.
  char small[4] = {'x', 'x', 'x', 'x'};
  CHECK(bve_segment_args(&ok, &hd, "a", "b", small, 4) > 4);
  CHECK(small[0] == 'x' && small[3] == 'x');
}

void test_finish() {
  BveMix mix{10, 0.3, 0, 0, 0, 1};
  Args a = finish(mix);
  CHECK(!has(a, "-filter_complex"));
  CHECK(has(a, "0:a:0"));
  CHECK(has(a, "+faststart"));

  mix.faststart = 0;
  CHECK(!has(finish(mix), "+faststart"));

  mix.normalize = 1;
  CHECK(contains(after(finish(mix), "-filter_complex"), "loudnorm"));

  mix.has_music = 1;
  mix.duck = 1;
  a = finish(mix, "song.mp3");
  CHECK(has(a, "-stream_loop"));
  CHECK(has(a, "song.mp3"));
  std::string graph = after(a, "-filter_complex");
  CHECK(contains(graph, "sidechaincompress"));
  CHECK(contains(graph, "atrim=duration=10.000"));
  CHECK(contains(graph, "afade=t=out:st=8.000:d=2.000"));

  mix.duck = 0;
  CHECK(!contains(after(finish(mix, "song.mp3"), "-filter_complex"),
                  "sidechaincompress"));
  CHECK(bve_finish_args(&mix, "l", nullptr, "o", nullptr, 0) == -4);
  mix.music_volume = 5;
  CHECK(bve_finish_args(&mix, "l", "m", "o", nullptr, 0) == -3);
}

void test_copy_and_others() {
  const Args copy = args([](char* out, int32_t cap) {
    return bve_copy_args("in.mp4", "saf:3.mp4", out, cap);
  });
  CHECK(!has(copy, "+faststart"));
  CHECK(!has(copy, "-movflags"));
  CHECK(after(copy, "-c") == "copy");
  CHECK(after(copy, "-f") == "mp4");
  CHECK(copy.back() == "saf:3.mp4");

  const Args picture = args([](char* out, int32_t cap) {
    return bve_thumbnail_args("in.mp4", 2.5, 96, "t.jpg", out, cap);
  });
  CHECK(after(picture, "-ss") == "2.500");
  CHECK(after(picture, "-vf") == "scale=-2:96");
  CHECK(bve_thumbnail_args("in.mp4", 1, 97, "t.jpg", nullptr, 0) == -5);
  CHECK(bve_thumbnail_args("in.mp4", -1, 96, "t.jpg", nullptr, 0) == -5);

  const Args quiet = args([](char* out, int32_t cap) {
    return bve_silence_args("in.mp4", 1, 5, -35, 0.6, out, cap);
  });
  CHECK(after(quiet, "-ss") == "1.000");
  CHECK(after(quiet, "-t") == "5.000");
  CHECK(contains(after(quiet, "-af"), "silencedetect=noise=-35.0dB:d=0.600"));
  CHECK(bve_silence_args("in.mp4", 0, 5, 3, 0.6, nullptr, 0) == -5);

  const Args proxy = args([](char* out, int32_t cap) {
    return bve_proxy_args("in.mp4", "p.mp4", out, cap);
  });
  CHECK(contains(after(proxy, "-vf"), "540"));
}

struct Kept {
  std::vector<double> times;
  int32_t count;
};

Kept keep(const char* log, double start, double length) {
  std::vector<double> pairs(32);
  const int32_t count =
      bve_keep_ranges(log, start, length, 0.15, 0.1, pairs.data(), 16);
  pairs.resize(count > 0 ? static_cast<size_t>(count) * 2 : 0);
  return {pairs, count};
}

bool near(const std::vector<double>& got, const std::vector<double>& want) {
  return got.size() == want.size() &&
         std::ranges::equal(got, want, [](double a, double b) {
           return std::abs(a - b) < 1e-6;
         });
}

void test_keep_ranges() {
  const char* log =
      "Input #0 ...\n"
      "[silencedetect @ 0x1] silence_start: 0\n"
      "[silencedetect @ 0x1] silence_end: 1.02 | silence_duration: 1.02\n"
      "[silencedetect @ 0x1] silence_start: 3\n"
      "[silencedetect @ 0x1] silence_end: 4 | silence_duration: 1\n"
      "[silencedetect @ 0x1] silence_start: 9.5\n";
  CHECK(near(keep(log, 0, 10).times, {0.87, 3.15, 3.85, 9.65}));
  CHECK(near(keep(log, 5, 10).times, {5.87, 8.15, 8.85, 14.65}));

  const Kept all = keep("silence_start: -0.00133\n", 2, 4);
  CHECK(all.count == 0);
  CHECK(near(keep("nothing here", 2, 4).times, {2, 6}));
  // Exponent notation and a silence that lasts to the end.
  CHECK(near(keep("silence_start: 1e+00\nsilence_end: 2.5e0", 0, 2.5).times,
             {0, 1.15}));
  // Short gaps disappear once both sides are padded.
  CHECK(near(keep("silence_start: 1\nsilence_end: 1.2\n", 0, 3).times,
             {0, 3}));

  double one[2] = {-1, -1};
  CHECK(bve_keep_ranges(log, 0, 10, 0.15, 0.1, one, 1) == 2);
  CHECK(std::abs(one[0] - 0.87) < 1e-6);
  CHECK(bve_keep_ranges(nullptr, 0, 10, 0.15, 0.1, one, 1) == -4);
  CHECK(bve_keep_ranges(log, 0, 0, 0.15, 0.1, one, 1) == -5);
}

}  // namespace

int main() {
  test_frame_count();
  test_segment();
  test_marks();
  test_errors();
  test_finish();
  test_copy_and_others();
  test_keep_ranges();
  std::printf(failures == 0 ? "All engine tests passed\n"
                            : "%d engine test(s) failed\n",
              failures);
  return failures == 0 ? 0 : 1;
}
