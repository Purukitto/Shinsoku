import 'package:material_ui/material_ui.dart';

import '../../models/browser.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../widgets/s_btn.dart';

/// In place of a page that couldn't be opened: why, in words, and another try.
class FailedPage extends StatelessWidget {
  const FailedPage({super.key, required this.url, required this.kind, required this.onRetry});

  final String url;

  /// As `BrowserTab.failed` has it.
  final String kind;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final site = hostOf(url).isEmpty ? 'this page' : hostOf(url);
    final (icon, title, text) = switch (kind) {
      'offline' => (
        Icons.wifi_off_rounded,
        'You’re offline',
        'Connect to Wi-Fi or mobile data, then try again.',
      ),
      'certificate' => (
        Icons.gpp_bad_outlined,
        'This connection isn’t safe',
        'The certificate $site sent isn’t valid, so someone could be posing as it. '
            'Shinsoku didn’t open it.',
      ),
      'host' => (
        Icons.search_off_rounded,
        'Can’t find $site',
        'Check the address for a typing mistake.',
      ),
      'timeout' => (
        Icons.hourglass_empty_rounded,
        '$site took too long',
        'It may be busy. Try again in a moment.',
      ),
      'dns' => (
        Icons.dns_outlined,
        'Can’t reach $site',
        'It’s looked up with secure DNS. If other sites don’t open either, check the server '
            'in Browser settings.',
      ),
      'connect' => (
        Icons.cloud_off_rounded,
        '$site isn’t answering',
        'It may be down for now. Try again in a moment.',
      ),
      _ => (
        Icons.cloud_off_rounded,
        'Can’t open $site',
        'Something went wrong while loading it. Try again in a moment.',
      ),
    };
    return ColoredBox(
      color: c.bg0,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 32, color: kind == 'certificate' ? c.danger : c.mid),
              const SizedBox(height: 14),
              Text(title, textAlign: TextAlign.center, style: c.text.head(size: 19)),
              const SizedBox(height: 8),
              Text(
                text,
                textAlign: TextAlign.center,
                style: c.text.uiBase(color: c.mid),
              ),
              const SizedBox(height: 18),
              SBtn(
                kind: BtnKind.solid,
                icon: Icons.refresh_rounded,
                onPressed: onRetry,
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
