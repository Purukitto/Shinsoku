import 'package:flutter/services.dart';

/// A folder picked with Android's folder picker.
///
/// The engine writes by path. When the picked folder is one Android lets the
/// app write to by path ([direct]), [path] is that folder. Otherwise [path] is
/// a staging folder of the app's own and each finished file is moved into
/// [tree] through the picker's grant (see `Storage.kt`).
class PickedFolder {
  const PickedFolder({required this.path, this.tree = '', this.label = ''});

  /// Where the engine writes.
  final String path;

  /// The picker's link to the folder, when finished files are moved into it;
  /// empty for a folder used by path.
  final String tree;

  /// What to show for it: its path, or its name when it has none.
  final String label;

  /// The engine saves into the folder itself.
  bool get direct => tree.isEmpty;

  /// Where the app moves finished files to, if anywhere.
  String? get moveTo => direct ? null : tree;

  String get shown => label.isNotEmpty ? label : path;

  static PickedFolder? fromMap(Map<Object?, Object?>? m) {
    if (m == null) return null;
    return PickedFolder(
      path: m['path'] as String,
      tree: m['direct'] == true ? '' : m['tree'] as String,
      label: m['label'] as String? ?? '',
    );
  }
}

/// What the hidden download folder is called wherever it shows.
const hiddenLabel = 'Hidden folder';

/// A finished file once moved: its path or content link, the folder shown
/// for it, and its name there.
typedef MovedFile = ({String path, String dir, String name});

/// Android's side of storage (`Storage.kt`, `MainActivity.kt`).
abstract final class AndroidStorage {
  static const _storage = MethodChannel('shinsoku/storage');

  /// The folder picker needs a window, so `MainActivity` answers it.
  static const _folders = MethodChannel('shinsoku/folders');

  /// Opens Android's folder picker; null when nothing was picked.
  static Future<PickedFolder?> pickFolder({String? startAt}) async {
    final m = await _folders.invokeMapMethod<Object?, Object?>('pick', startAt);
    return PickedFolder.fromMap(m);
  }

  /// Lets go of the grant for a picked folder no longer in use.
  static Future<void> release(String tree) async {
    if (tree.isEmpty) return;
    await _safe(() => _storage.invokeMethod<void>('release', tree));
  }

  /// Whether access to a picked folder is still held.
  static Future<bool> granted(String tree) async =>
      await _safe(() => _storage.invokeMethod<bool>('granted', tree)) ?? false;

  /// Shinsoku's own folder, which the gallery and other apps don't see.
  static Future<String?> hiddenDir() => _safe(() => _storage.invokeMethod<String>('hiddenDir'));

  /// Moves finished file [src] into picked folder [tree], under [rel].
  static Future<MovedFile> moveInto(String src, String tree, String rel) async => _moved(
    await _storage.invokeMapMethod<String, String>('moveInto', {
      'src': src,
      'tree': tree,
      'rel': rel,
    }),
  );

  /// Moves finished file [src] into folder [dir] by path.
  static Future<MovedFile> moveTo(String src, String dir) async =>
      _moved(await _storage.invokeMapMethod<String, String>('moveTo', {'src': src, 'dir': dir}));

  static MovedFile _moved(Map<String, String>? m) =>
      (path: m!['path']!, dir: m['dir']!, name: m['name']!);

  /// Opens a finished download in the app for its type; false when none
  /// takes it or the file is gone.
  static Future<bool> open(String path, String name) async =>
      await _safe(() => _storage.invokeMethod<bool>('open', {'path': path, 'name': name})) ?? false;

  static Future<bool> exists(String path) async =>
      await _safe(() => _storage.invokeMethod<bool>('exists', path)) ?? false;

  /// Asks for the screen lock before something private is shown; true when
  /// confirmed, or when the phone has no screen lock.
  static Future<bool> confirmOwner(String reason) async =>
      await _safe(() => _folders.invokeMethod<bool>('confirm', reason)) ?? false;

  static Future<T?> _safe<T>(Future<T?> Function() call) async {
    try {
      return await call();
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
