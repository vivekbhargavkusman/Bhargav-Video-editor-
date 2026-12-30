// Where the project is kept on disk: a .vexproj file that is replaced safely,
// with a few snapshots to fall back on when it cannot be read.
import 'dart:io';

import 'timeline.dart';

typedef Project = ({List<Clip> clips, Settings settings, List<Media> media});

class ProjectStore {
  ProjectStore(this.folder, {this.snapshots = 3});

  final Directory folder;
  final int snapshots;
  var _saves = 0;

  File get file => File('${folder.path}/project.vexproj');
  File snapshotFile(int n) => File('${folder.path}/snapshot-$n.vexproj');

  /// Writing aside first means a crash cannot leave half a project file.
  Future<void> save(String text) async {
    final partial = File('${file.path}.tmp');
    await partial.writeAsString(text, flush: true);
    await partial.rename(file.path);
    if (++_saves % 20 == 0) await snapshot();
  }

  /// The saved project, or else the newest snapshot that can be read
  /// ([recovered] is then true). Null when there is nothing to open.
  Future<({Project project, bool recovered})?> load() async {
    // Version 0.5 and earlier kept the project in project.json.
    final old = File('${folder.path}/project.json');
    if (!await file.exists() && await old.exists()) await old.copy(file.path);
    final project = await _read(file);
    if (project != null) return (project: project, recovered: false);
    // Keep what could not be read, so that a save does not destroy it.
    if (await file.exists()) {
      await file.rename('${folder.path}/unreadable.vexproj');
    }
    for (var n = 1; n <= snapshots; n++) {
      final found = await _read(snapshotFile(n));
      if (found != null) {
        await snapshotFile(n).copy(file.path);
        return (project: found, recovered: true);
      }
    }
    return null;
  }

  /// Keeps a copy of the current project as snapshot 1; older ones move up.
  Future<void> snapshot() async {
    if (await _read(file) == null) return;
    final newest = snapshotFile(1);
    if (await newest.exists() &&
        await newest.readAsString() == await file.readAsString()) {
      return;
    }
    for (var n = snapshots - 1; n >= 1; n--) {
      final from = snapshotFile(n);
      if (await from.exists()) await from.rename(snapshotFile(n + 1).path);
    }
    await file.copy(newest.path);
  }

  static Future<Project?> _read(File file) async {
    try {
      if (!await file.exists()) return null;
      return decodeProject(await file.readAsString());
    } catch (_) {
      return null; // damaged, or made by a newer version
    }
  }
}
