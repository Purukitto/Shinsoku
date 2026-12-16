import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show AnyhowException;
import 'package:url_launcher/url_launcher.dart';

import '../models/download_item.dart';
import '../rust/api.dart' as rust;
import '../services/tray_service.dart';
import '../services/version_service.dart';
import '../store.dart';
import 'downloads_provider.dart';
import 'settings_provider.dart';

/// Running app version (e.g. "0.1.0"), read from the bundle.
final appVersionProvider = FutureProvider<String>((ref) => VersionService.current());

/// Where updating stands.
enum UpdateStage {
  /// Not looked yet, or the Play build, which Play updates.
  idle,
  checking,
  upToDate,

  /// A newer version is out and hasn't been fetched.
  available,
  downloading,

  /// Downloaded and checked: it goes in on the next restart (desktop), or
  /// once Android's installer has it.
  ready,
  failed,
}

@immutable
class UpdateState {
  const UpdateState({
    this.stage = UpdateStage.idle,
    this.current,
    this.version,
    this.notes,
    this.pageUrl,
    this.progress,
    this.error,
    this.checkedAt,
    this.canInstall = false,
    this.staged,
    this.newIn,
    this.justUpdated = false,
  });

  final UpdateStage stage;

  /// The version running.
  final String? current;

  /// The newer version, while there is one.
  final String? version;

  /// Release notes: the newer version's, or after an update the running one's.
  final String? notes;
  final String? pageUrl;

  /// 0–1 while downloading; null when the size isn't known.
  final double? progress;

  /// Why the last check or download failed, in plain words.
  final String? error;
  final DateTime? checkedAt;

  /// This copy updates itself; otherwise an update links to its page.
  final bool canInstall;

  /// Desktop: the folder of the unpacked new build. Android: the APK.
  final String? staged;

  /// The version this copy was just updated to, whose notes [notes] are.
  final String? newIn;

  /// Set once after an update, until the window has said so.
  final bool justUpdated;

  bool get hasUpdate => version != null;

  UpdateState copyWith({
    UpdateStage? stage,
    String? current,
    String? Function()? version,
    String? Function()? notes,
    String? Function()? pageUrl,
    double? Function()? progress,
    String? Function()? error,
    DateTime? checkedAt,
    bool? canInstall,
    String? Function()? staged,
    String? Function()? newIn,
    bool? justUpdated,
  }) => UpdateState(
    stage: stage ?? this.stage,
    current: current ?? this.current,
    version: version != null ? version() : this.version,
    notes: notes != null ? notes() : this.notes,
    pageUrl: pageUrl != null ? pageUrl() : this.pageUrl,
    progress: progress != null ? progress() : this.progress,
    error: error != null ? error() : this.error,
    checkedAt: checkedAt ?? this.checkedAt,
    canInstall: canInstall ?? this.canInstall,
    staged: staged != null ? staged() : this.staged,
    newIn: newIn != null ? newIn() : this.newIn,
    justUpdated: justUpdated ?? this.justUpdated,
  );
}

/// Looks for a newer release soon after starting and every six hours, fetches
/// and checks it in the background (unless turned off in Settings), and puts
/// it in on a restart. Never in the Play build: Play updates it, and its rules
/// forbid updating from anywhere else.
class UpdateNotifier extends Notifier<UpdateState> {
  Timer? _timer;
  Release? _release;

  @override
  UpdateState build() {
    ref.onDispose(() => _timer?.cancel());
    if (store == Store.play) return const UpdateState();
    Future.microtask(_start);
    return const UpdateState();
  }

  Future<void> _start() async {
    try {
      final current = await ref.read(appVersionProvider.future);
      state = state.copyWith(current: current, canInstall: VersionService.canInstall);
      await _afterUpdate(current);
      await check();
      if (kReleaseMode) _timer = Timer.periodic(const Duration(hours: 6), (_) => check());
    } catch (_) {
      /* no version or no data folder (tests, odd platforms): nothing to offer */
    }
  }

  /// What a restart into a new version leaves to do: carry on the downloads it
  /// stopped, say what changed, and drop the build it came from.
  Future<void> _afterUpdate(String current) async {
    final ids = await VersionService.takeResume();
    final downloads = ref.read(downloadsProvider.notifier);
    for (final id in ids) {
      downloads.resume(id);
    }
    final failed = await VersionService.takeFailure();
    if (failed != null) {
      state = state.copyWith(
        stage: UpdateStage.failed,
        error: () => 'The update couldn’t go in: $failed',
      );
    }
    final last = await VersionService.swapLastRun(current);
    if (last != null && VersionService.isNewer(current, last)) {
      state = state.copyWith(newIn: () => current, notes: () => null, justUpdated: true);
      final notes = await VersionService.notesFor(current);
      if (notes != null) state = state.copyWith(notes: () => notes);
    }
    await VersionService.clearBuilds();
  }

  /// Ask GitHub for the latest release; fetch it when it's newer and fetching
  /// on its own is on.
  Future<void> check() async {
    if (store == Store.play) return;
    if (state.stage == UpdateStage.downloading || state.stage == UpdateStage.ready) return;
    state = state.copyWith(stage: UpdateStage.checking, error: () => null);
    final String current = state.current ?? await ref.read(appVersionProvider.future);
    final release = await VersionService.latest();
    final now = DateTime.now();
    if (release == null) {
      state = state.copyWith(
        stage: UpdateStage.failed,
        error: () => 'Couldn’t reach GitHub to check',
        checkedAt: now,
      );
      return;
    }
    _release = release;
    if (!VersionService.isNewer(release.version, current)) {
      state = state.copyWith(stage: UpdateStage.upToDate, version: () => null, checkedAt: now);
      return;
    }
    state = state.copyWith(
      stage: UpdateStage.available,
      version: () => release.version,
      notes: () => release.notes,
      newIn: () => null,
      pageUrl: () => release.pageUrl,
      checkedAt: now,
    );
    if (state.canInstall && ref.read(settingsProvider).autoUpdate) await download();
  }

  /// Fetch the newer version and check it against the signed list of files.
  /// Where this copy can't update itself, open the release page instead.
  Future<void> download() async {
    final release = _release;
    final version = state.version;
    if (release == null || version == null) return;
    if (!state.canInstall) return openPage();
    final name = await VersionService.assetFor(version);
    final url = name == null ? null : release.assets[name];
    final manifest = release.assets['update.json'];
    final signature = release.assets['update.json.sig'];
    if (url == null || manifest == null || signature == null) {
      // a release made without the signing key, or with no build for this system
      state = state.copyWith(stage: UpdateStage.available, canInstall: false);
      return;
    }
    state = state.copyWith(stage: UpdateStage.downloading, progress: () => 0, error: () => null);
    try {
      final signed = await rust.fetchUpdateManifest(
        manifestUrl: manifest,
        signatureUrl: signature,
        version: version,
      );
      final sha = signed.files.where((f) => f.name == name).firstOrNull?.sha256;
      if (sha == null) throw StateError('The update has no file for this system');
      final dir = '${(await VersionService.dir()).path}/$version';
      final dest = '$dir/$name';
      await for (final p in rust.downloadUpdate(url: url, dest: dest, sha256: sha)) {
        state = state.copyWith(
          progress: () =>
              p.total > BigInt.zero ? (p.received.toDouble() / p.total.toDouble()) : null,
        );
      }
      final staged = Platform.isAndroid
          ? dest
          : await rust.extractUpdate(archive: dest, into: '$dir/app');
      await VersionService.saveNotes(version, release.notes);
      state = state.copyWith(stage: UpdateStage.ready, staged: () => staged, progress: () => 1);
    } catch (e) {
      state = state.copyWith(stage: UpdateStage.failed, error: () => _plain(e));
    }
  }

  /// Desktop: stop the downloads (saving where each got to), start the new
  /// build, which puts itself in place once this one has quit, and quit.
  Future<void> restartToUpdate() async {
    final staged = state.staged;
    if (staged == null || Platform.isAndroid) return;
    final ids = await rust.holdForRestart(engine: ref.read(engineProvider));
    await VersionService.saveResume(ids);
    try {
      await VersionService.startApplying(staged);
    } catch (e) {
      // the new build won't start: carry on as this version
      for (final id in ids) {
        ref.read(downloadsProvider.notifier).resume(id);
      }
      state = state.copyWith(stage: UpdateStage.failed, error: () => _plain(e));
      return;
    }
    await TrayService.instance.quit();
  }

  /// Android: hand the APK to the installer. The first time, Android asks to
  /// let Shinsoku install apps; then Install has to be tapped again.
  Future<void> install() async {
    final apk = state.staged;
    if (apk == null || !Platform.isAndroid) return;
    // installing ends this process; the next start carries these on
    await VersionService.saveResume([
      for (final d in ref.read(downloadsProvider))
        if (d.status == DownloadStatus.downloading || d.status == DownloadStatus.queued) d.id,
    ]);
    final r = await VersionService.install(apk);
    state = state.copyWith(
      error: () => r == 'permission'
          ? 'Allow Shinsoku to install apps, then tap Install again'
          : r == 'started'
          ? null
          : 'Android’s installer didn’t open',
    );
  }

  Future<void> openPage() async {
    final url = state.pageUrl;
    if (url != null) await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  /// The window has said the app was updated.
  void ackJustUpdated() => state = state.copyWith(justUpdated: false);

  static String _plain(Object e) => switch (e) {
    AnyhowException(:final message) => message,
    StateError(:final message) => message,
    _ => '$e',
  };
}

final updateProvider = NotifierProvider<UpdateNotifier, UpdateState>(UpdateNotifier.new);
