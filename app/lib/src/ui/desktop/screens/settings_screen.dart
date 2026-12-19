import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../models/format.dart';
import '../../../models/off_peak.dart';
import '../../../platform.dart';
import '../../../providers/autostart_provider.dart';
import '../../../providers/capture_provider.dart';
import '../../../providers/downloads_provider.dart';
import '../../../providers/network_provider.dart';
import '../../../providers/quick_add_provider.dart';
import '../../../providers/settings_provider.dart';
import '../../../providers/version_provider.dart';
import '../../../rust/api.dart' as rust;
import '../../../rust/engine/download.dart' show NameConflict;
import '../../../services/extension_installer.dart';
import '../../../services/settings_service.dart';
import '../../../services/storage_service.dart';
import '../../../services/version_service.dart';
import '../../../store.dart';
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../widgets/folder_row.dart';
import '../../widgets/s_btn.dart';
import '../../widgets/s_toggle.dart';
import '../../widgets/segmented_control.dart';
import '../../widgets/volt_slider.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _showManual = false;

  /// The last Add to browser, and when, so a browser let in after it reads as done.
  InstallResult? _install;
  int _installAt = 0;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final set = ref.read(settingsProvider.notifier);
    final cap = isDesktop ? ref.watch(captureProvider) : CaptureState.empty;
    final capStatus = cap.enabled ? ref.watch(captureStatusProvider).value : null;
    final autostart = ref.read(autostartServiceProvider).supported;
    final u = ref.watch(updateProvider);
    // Play updates its own build; an update waiting, or just put in, goes first
    final updates = store == Store.play ? null : _updatesCard(u, s, set);
    final updatesFirst = u.stage == UpdateStage.ready || u.newIn != null;
    return SizedBox(
      width: 760,
      child: Column(
        children: [
          if (updatesFirst && updates != null) updates,
          _card(
            icon: Icons.bolt_rounded,
            title: 'Acceleration',
            children: [
              _row(
                'Connections per download',
                desc: 'Parallel segments a new download opens. Add can change it per download.',
                child: VoltSlider(
                  value: s.maxConnections.toDouble(),
                  min: 1,
                  max: 16,
                  onChanged: (v) => set.setMaxConnections(v.round()),
                  suffix: '×',
                ),
              ),
              _row(
                'Simultaneous downloads',
                desc: 'How many files transfer at once before others queue.',
                last: true,
                child: VoltSlider(
                  value: s.maxSimultaneous.toDouble(),
                  min: 1,
                  max: 8,
                  onChanged: (v) => set.setMaxSimultaneous(v.round()),
                ),
              ),
            ],
          ),
          _card(
            icon: Icons.speed_rounded,
            title: 'Bandwidth',
            children: [
              if (Platform.isAndroid) _wifiOnly(s, set),
              _row(
                'Download speed limit',
                desc: '0 means unlimited — use the full pipe.',
                child: VoltSlider(
                  value: s.downloadLimitMbps.toDouble(),
                  min: 0,
                  max: 200,
                  step: 5,
                  onChanged: (v) => set.setDownloadLimitMbps(v.round()),
                  fmt: (v) => v == 0 ? 'Unlimited' : '${v.toInt()} MB/s',
                ),
              ),
              _row(
                'Cap upload / seeding',
                desc: 'Throttle uploads so downloads stay fast.',
                child: SToggle(value: s.uploadCap, onChanged: set.setUploadCap),
              ),
              if (s.uploadCap)
                _row(
                  'Upload speed limit',
                  last: true,
                  child: VoltSlider(
                    value: s.uploadLimitMbps.toDouble(),
                    min: 1,
                    max: 100,
                    step: 1,
                    onChanged: (v) => set.setUploadLimitMbps(v.round()),
                    suffix: ' MB/s',
                  ),
                ),
            ],
          ),
          _card(
            icon: Icons.folder_rounded,
            title: 'Files',
            children: [
              _downloadFolder(s, set),
              if (Platform.isAndroid) _hiddenFolder(s, set),
              _row(
                'Sort into category folders',
                desc: 'Save into Videos, Images, Documents… subfolders of your download folder.',
                child: SToggle(value: s.categorize, onChanged: set.setCategorize),
              ),
              _row(
                'When a name is taken',
                desc: switch (s.nameConflict) {
                  NameConflict.rename => 'Keep both: the new file gets a number, like name (1).',
                  NameConflict.overwrite => 'Replace the old file once the new one finishes.',
                  NameConflict.skip => 'Skip the download and keep the file already there.',
                },
                // shrinks rather than overflows with large text
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SSegmented<NameConflict>(
                    options: const [
                      SOption(value: NameConflict.rename, label: 'Keep both'),
                      SOption(value: NameConflict.overwrite, label: 'Replace'),
                      SOption(value: NameConflict.skip, label: 'Skip'),
                    ],
                    value: s.nameConflict,
                    onChanged: set.setNameConflict,
                  ),
                ),
              ),
            ],
          ),
          _card(
            icon: Icons.schedule_rounded,
            title: 'Scheduling',
            children: [
              _row(
                'Off-peak hours',
                desc:
                    'Scheduled downloads start when these hours begin and stop when they '
                    'end, carrying on the next time.',
                child: _DayPicker(days: s.offPeakDays, onChanged: set.setOffPeakDays),
              ),
              _scheduleTimeline(s, set),
              _row(
                'Full speed off-peak',
                desc: 'Ignore the download speed limit during off-peak hours.',
                child: SToggle(value: s.offPeakFullSpeed, onChanged: set.setOffPeakFullSpeed),
              ),
            ],
          ),
          _card(
            icon: Icons.notifications_none_rounded,
            title: 'Notifications',
            children: [
              _row(
                'When a download finishes',
                desc: 'Say when a download finishes or fails, with a way to open the file.',
                last: true,
                child: SToggle(value: s.notifyWhenDone, onChanged: set.setNotifyWhenDone),
              ),
            ],
          ),
          if (autostart)
            _card(
              icon: Icons.power_settings_new_rounded,
              title: 'Startup',
              children: [
                _row(
                  Platform.isWindows ? 'Start with Windows' : 'Start when you sign in',
                  desc:
                      'Open in the tray when you sign in, so scheduled downloads run on their own.',
                  last: true,
                  child: SToggle(
                    value: ref.watch(autostartProvider),
                    onChanged: ref.read(autostartProvider.notifier).setEnabled,
                  ),
                ),
              ],
            ),
          _card(
            icon: Icons.content_paste_rounded,
            title: 'Capture',
            children: [
              _row(
                'Monitor clipboard',
                // a phone only lets the app in front read the clipboard
                desc: isDesktop
                    ? 'Catch links the moment you copy them and offer to download.'
                    : 'Offer to download a link you copied when you come back to Shinsoku.',
                last: !isDesktop,
                child: SToggle(value: s.clipboardMonitor, onChanged: set.setClipboardMonitor),
              ),
              if (ref.watch(quickAddSupportedProvider))
                _row(
                  'Quick add key',
                  desc: ref.watch(quickAddKeyProvider) == false && s.quickAddKey
                      ? 'Another app already uses Alt+Shift+D, so Shinsoku can’t.'
                      : 'Alt+Shift+D in any app brings up Add, with the link you copied.',
                  descStyle: ref.watch(quickAddKeyProvider) == false && s.quickAddKey
                      ? context.colors.text
                            .uiBase(color: context.colors.amber)
                            .copyWith(fontSize: 12.5)
                      : null,
                  child: SToggle(value: s.quickAddKey, onChanged: set.setQuickAddKey),
                ),
              // the extension is desktop only
              if (isDesktop) ...[
                _row(
                  'Browser integration',
                  desc:
                      'Capture downloads from Firefox & Chrome via the extension — '
                      'cookies and referrer included.',
                  last: !cap.enabled,
                  child: SToggle(
                    value: cap.enabled,
                    onChanged: (v) => ref.read(captureProvider.notifier).setEnabled(v),
                  ),
                ),
                if (cap.enabled) _captureDetails(cap, capStatus),
              ],
            ],
          ),
          _card(
            icon: Icons.palette_outlined,
            title: 'Appearance',
            children: [
              _row(
                'Theme',
                desc: 'System follows your device’s light or dark mode.',
                // shrinks rather than overflows on a narrow phone or with large text
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SSegmented<ThemeMode>(
                    options: const [
                      SOption(value: ThemeMode.system, label: 'System'),
                      SOption(value: ThemeMode.light, label: 'Light'),
                      SOption(value: ThemeMode.dark, label: 'Dark'),
                    ],
                    value: s.themeMode,
                    onChanged: set.setThemeMode,
                  ),
                ),
              ),
              if (s.themeMode != ThemeMode.light)
                _row(
                  'Pure black',
                  desc: 'Use true black in dark mode, which saves power on OLED screens.',
                  last: true,
                  child: SToggle(value: s.pureBlack, onChanged: set.setPureBlack),
                ),
            ],
          ),
          if (!updatesFirst && updates != null) updates,
        ],
      ),
    );
  }

  /// Where updating stands, the one thing to do about it, whether to fetch
  /// new versions by themselves, and what changed.
  Widget _updatesCard(UpdateState u, AppSettings s, SettingsNotifier set) {
    final c = context.colors;
    final update = ref.read(updateProvider.notifier);
    final v = u.version;
    final (String status, Color? tone) = switch (u.stage) {
      UpdateStage.idle || UpdateStage.checking => ('Looking for a newer version…', null),
      UpdateStage.upToDate => (
        u.newIn != null
            ? 'Updated to ${u.newIn} · up to date'
            : 'Up to date${u.checkedAt == null ? '' : ' · checked ${timeAgo(u.checkedAt!)}'}',
        c.mint,
      ),
      UpdateStage.available when u.canInstall => ('Version $v is out', c.accent),
      UpdateStage.available => ('Version $v is out; get it from its release page', c.accent),
      UpdateStage.downloading => (
        'Downloading $v${u.progress == null ? '' : ' · ${fmtPctWhole(u.progress!)}'}',
        null,
      ),
      UpdateStage.ready when Platform.isAndroid => ('Version $v is ready to install', c.accent),
      UpdateStage.ready => ('Version $v is ready: it goes in when Shinsoku restarts', c.accent),
      UpdateStage.failed => (u.error ?? 'Couldn’t check for updates', c.danger),
    };
    final Widget action = switch (u.stage) {
      UpdateStage.available when u.canInstall => SBtn(
        kind: BtnKind.primary,
        size: BtnSize.sm,
        icon: Icons.download_rounded,
        onPressed: update.download,
        child: Text('Download $v'),
      ),
      UpdateStage.available => SBtn(
        size: BtnSize.sm,
        icon: Icons.open_in_new_rounded,
        onPressed: update.openPage,
        child: const Text('Release page'),
      ),
      UpdateStage.ready => SBtn(
        kind: BtnKind.primary,
        size: BtnSize.sm,
        icon: Platform.isAndroid ? Icons.install_mobile_rounded : Icons.restart_alt_rounded,
        onPressed: Platform.isAndroid ? update.install : update.restartToUpdate,
        child: Text(Platform.isAndroid ? 'Install' : 'Restart to update'),
      ),
      UpdateStage.downloading => const SizedBox.shrink(),
      _ => SBtn(
        size: BtnSize.sm,
        icon: Icons.refresh_rounded,
        disabled: u.stage == UpdateStage.checking,
        onPressed: update.check,
        child: const Text('Check now'),
      ),
    };
    final notesFor = u.newIn ?? (u.stage == UpdateStage.ready ? v : null);
    final bullets = notesFor == null || u.notes == null ? const <String>[] : noteBullets(u.notes!);
    return _card(
      icon: Icons.system_update_alt_rounded,
      title: 'Updates',
      children: [
        _row(
          'Shinsoku ${u.current ?? ''}',
          desc: status,
          descStyle: c.text.uiBase(color: tone ?? c.mid).copyWith(fontSize: 12.5),
          child: action,
        ),
        if (u.stage == UpdateStage.downloading)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: u.progress,
                minHeight: 4,
                backgroundColor: c.bg3,
                valueColor: AlwaysStoppedAnimation(c.accent),
              ),
            ),
          ),
        _row(
          'Download updates by themselves',
          desc: u.canInstall
              ? 'Fetch a new version in the background, checked against Shinsoku’s signature. '
                    'It goes in when you restart.'
              : 'This copy can’t update itself, so a new version opens its release page.',
          last: bullets.isEmpty,
          child: SToggle(value: s.autoUpdate, onChanged: set.setAutoUpdate),
        ),
        if (bullets.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 16),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: c.line)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('What’s new in $notesFor', style: c.text.fieldLabel()),
                const SizedBox(height: 8),
                for (final b in bullets.take(8))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 7, right: 10),
                          child: Container(
                            width: 4,
                            height: 4,
                            decoration: BoxDecoration(color: c.mid, shape: BoxShape.circle),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            b,
                            style: c.text
                                .uiBase(color: c.soft)
                                .copyWith(fontSize: 13, height: 1.45),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (bullets.length > 8 && u.pageUrl != null)
                  SBtn(
                    kind: BtnKind.plain,
                    size: BtnSize.sm,
                    onPressed: update.openPage,
                    child: Text('And ${bullets.length - 8} more on the release page'),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _card({required IconData icon, required String title, required List<Widget> children}) {
    final c = context.colors;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: c.bg1,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 14),
            child: Row(
              children: [
                Icon(icon, size: 16, color: c.mid),
                const SizedBox(width: 10),
                Text(title, style: c.text.head(size: 15)),
              ],
            ),
          ),
          ...children,
        ],
      ),
    );
  }

  Widget _row(
    String title, {
    String? desc,
    TextStyle? descStyle,
    Widget? child,
    bool last = false,
  }) {
    final c = context.colors;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: c.text.uiMd().copyWith(fontWeight: FontWeight.w500, fontSize: 14)),
        if (desc != null) ...[
          const SizedBox(height: 3),
          Text(desc, style: descStyle ?? c.text.uiBase(color: c.mid).copyWith(fontSize: 12.5)),
        ],
      ],
    );
    // On a phone a toggle stays beside its title; wider controls go below it.
    final compact = isCompact(context);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: last
          ? null
          : BoxDecoration(
              border: Border(top: BorderSide(color: c.line)),
            ),
      child: child == null
          ? text
          : compact && child is! SToggle
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [text, const SizedBox(height: 14), child],
            )
          : Row(
              children: [
                Expanded(child: text),
                SizedBox(width: compact ? 16 : 24),
                if (compact)
                  child
                else
                  SizedBox(
                    width: 230,
                    child: Align(alignment: Alignment.centerRight, child: child),
                  ),
              ],
            ),
    );
  }

  /// Where new downloads go: any folder. On Android a folder the app may not
  /// write to by path still works: files are saved in Shinsoku's own storage
  /// and moved in when they finish, which the row says.
  Widget _downloadFolder(AppSettings s, SettingsNotifier set) {
    final c = context.colors;
    final target = ref.watch(saveTargetProvider).value;
    final picked = s.downloadDir;
    // the provider falls back to the default when the picked folder can't be used
    final unreachable =
        !s.hiddenFolder && picked.isNotEmpty && target != null && target.path != picked;
    final shown = target?.shown ?? '';
    final pickedName = s.downloadLabel.isNotEmpty ? s.downloadLabel : picked;
    return _row(
      'Download folder',
      desc: unreachable
          ? 'Can’t open $pickedName, so new downloads go to $shown.'
          : target?.moveTo != null
          ? '$shown\nSaved in Shinsoku’s own storage first, then moved here when done.'
          : shown,
      descStyle: unreachable
          ? c.text.uiBase(color: c.amber).copyWith(fontSize: 12.5)
          : c.text.monoSm(color: c.low).copyWith(fontSize: 12),
      last: true,
      child: s.hiddenFolder
          ? null
          // shrinks rather than overflows with large text
          : FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (picked.isNotEmpty) ...[
                    SBtn(
                      kind: BtnKind.plain,
                      size: BtnSize.sm,
                      onPressed: () => _useFolder(s, set, null),
                      child: const Text('Use default'),
                    ),
                    const SizedBox(width: 6),
                  ],
                  SBtn(
                    size: BtnSize.sm,
                    icon: Icons.folder_open_rounded,
                    onPressed: () async {
                      final f = await pickSaveFolder(
                        startAt: target?.path,
                        confirm: 'Use this folder',
                      );
                      if (f != null) _useFolder(s, set, f);
                    },
                    child: const Text('Change'),
                  ),
                ],
              ),
            ),
    );
  }

  /// Only new downloads go to [folder]; the old one's grant is let go unless
  /// a download still waits to be moved there.
  void _useFolder(AppSettings s, SettingsNotifier set, PickedFolder? folder) {
    final old = s.downloadTree;
    set.setDownloadFolder(folder);
    if (old.isEmpty || old == folder?.tree) return;
    if (!ref.read(downloadsProvider).any((d) => d.moveTo == old)) AndroidStorage.release(old);
  }

  /// Android: new downloads go to Shinsoku's own storage instead.
  Widget _hiddenFolder(AppSettings s, SettingsNotifier set) => _row(
    'Hidden folder',
    desc:
        'Save new downloads where the gallery and other apps can’t see them. They '
        'open from Shinsoku, and go if Shinsoku is uninstalled.',
    child: SToggle(value: s.hiddenFolder, onChanged: set.setHiddenFolder),
  );

  /// Android: downloads wait while the phone is on mobile data.
  Widget _wifiOnly(AppSettings s, SettingsNotifier set) {
    final c = context.colors;
    final held = ref.watch(networkHoldProvider);
    return _row(
      'Only on Wi-Fi',
      desc: held
          ? 'On mobile data now, so downloads wait. They carry on when Wi-Fi is back.'
          : 'Downloads wait on mobile data and carry on when Wi-Fi is back. Wi-Fi marked '
                'as metered counts as mobile data.',
      descStyle: held ? c.text.uiBase(color: c.amber).copyWith(fontSize: 12.5) : null,
      child: SToggle(value: s.wifiOnly, onChanged: set.setWifiOnly),
    );
  }

  /// Getting the extension in: Add to a browser, which then asks to be let in.
  /// The pairing code, endpoint and token sit under Manual setup, for an
  /// extension that can't ask. Shown only when enabled.
  Widget _captureDetails(CaptureState cap, rust.CaptureStatus? status) {
    final c = context.colors;
    final endpoint = 'http://127.0.0.1:${cap.port}';
    final running = (status?.running ?? cap.running) && cap.port != 0;
    final lastSeen = status?.lastSeenMs;
    final connected = running && lastSeen != null && lastSeen > 0;
    final captures = status?.captures ?? 0;

    final (statusLabel, statusColor) = !running
        ? ('Server not running', c.danger)
        : connected
        ? ('Browser connected${captures > 0 ? ' · $captures captured' : ''}', c.mint)
        : ('Listening — waiting for your browser', c.amber);

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 18),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(shape: BoxShape.circle, color: statusColor),
              ),
              const SizedBox(width: 8),
              Text(statusLabel, style: c.text.uiBase(color: statusColor).copyWith(fontSize: 12.5)),
            ],
          ),
          const SizedBox(height: 12),
          _extensionInstall(cap, running),
          if (cap.paired.isNotEmpty) ...[const SizedBox(height: 12), _pairedList(cap)],
          const SizedBox(height: 12),
          InkWell(
            onTap: () => setState(() => _showManual = !_showManual),
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _showManual ? Icons.expand_more_rounded : Icons.chevron_right_rounded,
                    size: 16,
                    color: c.mid,
                  ),
                  const SizedBox(width: 4),
                  Text('Manual setup', style: c.text.uiBase(color: c.mid).copyWith(fontSize: 12.5)),
                ],
              ),
            ),
          ),
          if (_showManual) ...[
            const SizedBox(height: 6),
            Text(
              'For an extension that can’t ask to be let in: paste the pairing code in its '
              'options once — it fills everything.',
              style: c.text.uiBase(color: c.low).copyWith(fontSize: 12),
            ),
            const SizedBox(height: 10),
            _detailField('Pairing code', cap.pairingCode, mono: true),
            const SizedBox(height: 8),
            _detailField('Endpoint', endpoint),
            const SizedBox(height: 8),
            _detailField('Token', cap.token, mono: true),
          ],
        ],
      ),
    );
  }

  /// A button per browser found. Once added, the extension asks to be let in,
  /// so there is nothing to paste.
  Widget _extensionInstall(CaptureState cap, bool running) {
    final c = context.colors;
    final browsers = ref.watch(browsersProvider);
    final install = _install;
    final letIn = cap.paired.where((p) => p.at >= _installAt).lastOrNull;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: c.bg0,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Extension', style: c.text.fieldLabel()),
          const SizedBox(height: 10),
          if (browsers.isEmpty)
            Row(
              children: [
                Expanded(
                  child: Text(
                    'No supported browser found here. The extension for Chrome, Edge, Brave '
                    'and Firefox is on the release page.',
                    style: c.text.uiBase(color: c.mid).copyWith(fontSize: 12.5),
                  ),
                ),
                const SizedBox(width: 12),
                SBtn(
                  size: BtnSize.sm,
                  icon: Icons.open_in_new_rounded,
                  onPressed: () => launchUrl(
                    Uri.https('github.com', '/Purukitto/Shinsoku/releases/latest'),
                    mode: LaunchMode.externalApplication,
                  ),
                  child: const Text('Release page'),
                ),
              ],
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final b in browsers)
                  SBtn(
                    size: BtnSize.sm,
                    kind: b.isDefault ? BtnKind.primary : BtnKind.ghost,
                    icon: Icons.extension_outlined,
                    disabled: !running,
                    onPressed: () => _addTo(b),
                    child: Text('Add to ${b.name}'),
                  ),
              ],
            ),
          if (install != null) ...[
            const SizedBox(height: 12),
            if (letIn != null) _pairedNote(letIn.name) else _installSteps(install),
          ],
        ],
      ),
    );
  }

  Future<void> _addTo(Browser b) async {
    final at = DateTime.now().millisecondsSinceEpoch;
    try {
      final result = await ExtensionInstaller.install(b);
      if (mounted) {
        setState(() {
          _install = result;
          _installAt = at;
        });
      }
    } on Exception {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('Couldn’t open ${b.name}. Try another browser.')));
    }
  }

  Widget _pairedNote(String name) {
    final c = context.colors;
    return Row(
      children: [
        Icon(Icons.check_circle_rounded, size: 15, color: c.mint),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            '$name is in. Its downloads now come here.',
            style: c.text.uiBase(color: c.mint).copyWith(fontSize: 12.5),
          ),
        ),
      ],
    );
  }

  /// The browsers let in, each with the code it was let in with, to forget it by.
  Widget _pairedList(CaptureState cap) {
    final c = context.colors;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: c.bg0,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      padding: const EdgeInsets.fromLTRB(12, 11, 8, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Browsers let in', style: c.text.fieldLabel()),
          const SizedBox(height: 4),
          for (final p in cap.paired.reversed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: p.name,
                            style: c.text.uiBase(color: c.hi).copyWith(fontSize: 12.5),
                          ),
                          TextSpan(
                            text: '  ${p.code}',
                            style: c.text.monoSm(color: c.low).copyWith(fontSize: 11.5),
                          ),
                          if (p.at > 0)
                            TextSpan(
                              text: '  · ${_letInOn(p.at)}',
                              style: c.text.uiBase(color: c.low).copyWith(fontSize: 12),
                            ),
                        ],
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  SBtn(
                    kind: BtnKind.plain,
                    size: BtnSize.sm,
                    onPressed: () => ref.read(captureProvider.notifier).forget(p),
                    child: const Text('Forget'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  static String _letInOn(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    if (d.year == now.year && d.month == now.month && d.day == now.day) return 'let in today';
    final year = d.year == now.year ? '' : ' ${d.year}';
    return 'let in ${d.day} ${_months[d.month - 1]}$year';
  }

  /// What's left to do in the browser; the extension asks to be let in after.
  Widget _installSteps(InstallResult r) {
    final c = context.colors;
    final name = r.browser.name;
    final body = c.text.uiBase(color: c.mid).copyWith(fontSize: 12.5, height: 1.45);
    final strong = body.copyWith(color: c.hi, fontWeight: FontWeight.w500);
    Widget step(int n, List<InlineSpan> spans) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 18,
            child: Text('$n', style: c.text.monoSm(color: c.accent).copyWith(fontSize: 12)),
          ),
          Expanded(
            child: Text.rich(TextSpan(children: spans), style: body),
          ),
        ],
      ),
    );
    final waiting = Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Text(
        'Then Shinsoku asks you to let $name in — this turns green once you have.',
        style: c.text.uiBase(color: c.low).copyWith(fontSize: 12),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: switch (r.step) {
        InstallStep.confirm => [
          step(1, [
            TextSpan(text: '$name is asking to add Shinsoku Capture. Click '),
            TextSpan(text: 'Add', style: strong),
            const TextSpan(text: '.'),
          ]),
          waiting,
        ],
        InstallStep.loadUnpacked => [
          Text('In the $name tab that just opened:', style: body),
          step(1, [
            const TextSpan(text: 'Turn on '),
            TextSpan(text: 'Developer mode', style: strong),
            const TextSpan(text: '.'),
          ]),
          step(2, [
            const TextSpan(text: 'Drag the highlighted '),
            TextSpan(text: 'chromium', style: strong),
            const TextSpan(text: ' folder onto the page, or click '),
            TextSpan(text: 'Load unpacked', style: strong),
            const TextSpan(text: ' and paste its path — it’s copied.'),
          ]),
          const SizedBox(height: 10),
          _detailField('Folder', r.path, mono: true),
          waiting,
        ],
        InstallStep.loadTemporary => [
          Text(
            '$name keeps only signed add-ons, and this build has no signed copy, so it '
            'can load it until $name restarts:',
            style: body,
          ),
          step(1, [
            const TextSpan(text: 'In the tab that just opened, click '),
            TextSpan(text: 'Load Temporary Add-on', style: strong),
            const TextSpan(text: '.'),
          ]),
          step(2, [
            const TextSpan(text: 'Paste the path of '),
            TextSpan(text: 'manifest.json', style: strong),
            const TextSpan(text: ' — it’s copied — and open it.'),
          ]),
          const SizedBox(height: 10),
          _detailField('Manifest', r.path, mono: true),
          waiting,
        ],
      },
    );
  }

  Widget _detailField(String label, String value, {bool mono = false}) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.bg0,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      child: Row(
        children: [
          SizedBox(width: 72, child: Text(label, style: c.text.fieldLabel())),
          Expanded(
            child: Text(
              value,
              style: (mono ? c.text.monoSm() : c.text.uiMd()).copyWith(fontSize: 12.5),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          _CopyChip(text: value),
        ],
      ),
    );
  }

  Widget _scheduleTimeline(AppSettings s, SettingsNotifier set) {
    final c = context.colors;
    final label = 'Off-peak ${fmtClock(s.offPeakStartMin)}–${fmtClock(s.offPeakEndMin)}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _TimeStepper(
                  label: 'From',
                  minutes: s.offPeakStartMin,
                  onChanged: (m) => set.setOffPeakWindow(m, s.offPeakEndMin),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _TimeStepper(
                  label: 'To',
                  minutes: s.offPeakEndMin,
                  onChanged: (m) => set.setOffPeakWindow(s.offPeakStartMin, m),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            height: 52,
            decoration: BoxDecoration(
              color: c.bg0,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line),
            ),
            clipBehavior: Clip.hardEdge,
            child: Stack(
              children: [
                // full-speed window across the day (wraps past midnight as two bands)
                Positioned.fill(
                  child: Row(children: _windowBands(s.offPeakStartMin, s.offPeakEndMin)),
                ),
                // hour ticks — one cheap paint instead of 24 widgets
                Positioned.fill(child: CustomPaint(painter: _ScheduleTicks(c.lineHi))),
                // label
                Positioned(
                  left: 10,
                  top: 8,
                  child: Text(label, style: c.text.uiSm(color: c.accent).copyWith(fontSize: 11)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final t in ['00:00', '06:00', '12:00', '18:00', '24:00'])
                Text(t, style: c.text.monoSm(color: c.low).copyWith(fontSize: 10)),
            ],
          ),
        ],
      ),
    );
  }

  /// Flex-weighted day strip (1440 min wide): full-speed window shaded, rest
  /// empty. A wrapping window (start > end) shades both ends.
  List<Widget> _windowBands(int start, int end) {
    final c = context.colors;
    Widget band(int mins) => Expanded(
      flex: mins,
      child: ColoredBox(color: c.accent.withValues(alpha: 0.16)),
    );
    Widget gap(int mins) => Expanded(flex: mins, child: const SizedBox());
    final out = <Widget>[];
    void add(Widget Function(int) w, int mins) {
      if (mins > 0) out.add(w(mins));
    }

    if (start == end) {
      add(gap, 1440);
    } else if (start < end) {
      add(gap, start);
      add(band, end - start);
      add(gap, 1440 - end);
    } else {
      add(band, end);
      add(gap, start - end);
      add(band, 1440 - start);
    }
    return out;
  }
}

/// Compact 30-min time spinner matching the dark/mono aesthetic (no Material
/// clock dialog). Wraps at midnight.
class _TimeStepper extends StatelessWidget {
  const _TimeStepper({required this.label, required this.minutes, required this.onChanged});

  static const _step = 30;
  final String label;
  final int minutes;
  final ValueChanged<int> onChanged;

  // Dart's % returns a non-negative result for a positive divisor, so this wraps
  // cleanly across midnight in both directions.
  void _bump(int delta) => onChanged((minutes + delta) % 1440);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.bg0,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: c.text.fieldLabel().copyWith(fontSize: 11)),
                const SizedBox(height: 2),
                Text(
                  fmtClock(minutes),
                  style: TextStyle(fontFamily: kFontMono, fontSize: 15, color: c.hi),
                ),
              ],
            ),
          ),
          _StepBtn(icon: Icons.remove_rounded, onTap: () => _bump(-_step)),
          const SizedBox(width: 4),
          _StepBtn(icon: Icons.add_rounded, onTap: () => _bump(_step)),
        ],
      ),
    );
  }
}

/// One toggle per weekday, Monday first, over the off-peak day mask.
class _DayPicker extends StatelessWidget {
  const _DayPicker({required this.days, required this.onChanged});

  static const _names = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  final int days;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 7; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          _day(c, i, on: days & (1 << i) != 0),
        ],
      ],
    );
  }

  Widget _day(SColors c, int i, {required bool on}) => Tooltip(
    message: _names[i],
    child: Semantics(
      label: _names[i],
      selected: on,
      button: true,
      child: InkWell(
        onTap: () => onChanged(days ^ (1 << i)),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? c.accentWash : c.bg0,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: on ? c.accent.withValues(alpha: 0.35) : c.line),
          ),
          child: Text(
            _names[i][0],
            style: c.text
                .monoSm(color: on ? c.accent : c.low)
                .copyWith(fontSize: 11.5, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    ),
  );
}

class _StepBtn extends StatelessWidget {
  const _StepBtn({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: c.bg2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.line),
        ),
        child: Icon(icon, size: 15, color: c.mid),
      ),
    );
  }
}

/// Faint hour ticks across the schedule timeline, drawn in a single paint pass
/// (taller marks every 6 hours).
class _ScheduleTicks extends CustomPainter {
  const _ScheduleTicks(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (int h = 1; h < 24; h++) {
      final x = size.width * h / 24;
      final len = h % 6 == 0 ? 12.0 : 6.0;
      canvas.drawLine(Offset(x, size.height - len), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_ScheduleTicks oldDelegate) => oldDelegate.color != color;
}

/// Copy-to-clipboard button with a brief check-mark confirmation.
class _CopyChip extends StatefulWidget {
  const _CopyChip({required this.text});
  final String text;

  @override
  State<_CopyChip> createState() => _CopyChipState();
}

class _CopyChipState extends State<_CopyChip> {
  bool _done = false;
  Timer? _t;

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.text));
    setState(() => _done = true);
    _t?.cancel();
    _t = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _done = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return IconButton(
      onPressed: _copy,
      iconSize: 15,
      visualDensity: VisualDensity.compact,
      splashRadius: 16,
      tooltip: 'Copy',
      icon: Icon(_done ? Icons.check_rounded : Icons.copy_rounded, color: _done ? c.mint : c.low),
    );
  }
}
