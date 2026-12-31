// Compiles the C++23 engine in src/ for whatever platform is being built.
// Flutter runs this by itself during `flutter build` and `flutter test`.
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final os = input.config.code.targetOS;
    final builder = CBuilder.library(
      name: 'bve_core',
      assetName: 'bve_core.dart', // the Dart file that declares the functions
      sources: ['src/bve_core.cpp'],
      includes: ['src'],
      language: Language.cpp,
      std: os == OS.windows ? 'c++latest' : 'c++23',
      // Linked in statically so it cannot clash with other plugins.
      cppLinkStdLib: os == OS.android ? 'c++_static' : null,
      // Android keeps maths functions such as pow in their own library. Without
      // it the engine builds but cannot be loaded on the phone.
      libraries: [if (os == OS.android) 'm'],
      flags: [
        if (os == OS.windows) ...['/EHsc', '/utf-8'],
        // A function that is missing now fails the build, not the app.
        if (os == OS.android) '-Wl,--no-undefined',
      ],
    );
    await builder.run(input: input, output: output);
  });
}
