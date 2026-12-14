import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../providers/capture_provider.dart';
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../widgets/s_btn.dart';

/// Asks the user whether to let in a browser whose extension asked to send its
/// downloads here. The extension shows the same [code], so a browser the user
/// didn't connect stands out. Closes by itself once the browser stops asking.
class PairPrompt extends ConsumerStatefulWidget {
  const PairPrompt({super.key, required this.browser, required this.code});

  final String browser;
  final String code;

  @override
  ConsumerState<PairPrompt> createState() => _PairPromptState();
}

class _PairPromptState extends ConsumerState<PairPrompt> {
  bool _done = false;

  void _close() {
    if (_done || !mounted) return;
    _done = true;
    Navigator.of(context).pop();
  }

  Future<void> _answer(bool allow) async {
    if (_done) return;
    final notifier = ref.read(captureProvider.notifier);
    _close();
    await notifier.answer(allow: allow);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(capturePairAskProvider, (_, next) {
      if (next case AsyncData(:final value) when value?.code != widget.code) _close();
    });
    final c = context.colors;
    final body = c.text.uiBase(color: c.mid).copyWith(fontSize: 13, height: 1.5);
    return Dialog(
      backgroundColor: Colors.transparent,
      child: Container(
        width: 440,
        decoration: BoxDecoration(
          color: c.bg2,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: c.lineHi),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.6),
              blurRadius: 80,
              offset: const Offset(0, 30),
            ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.extension_outlined, size: 17, color: c.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('Let ${widget.browser} send downloads here?', style: c.text.uiLg()),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              'Shinsoku Capture in ${widget.browser} is asking to hand its downloads to '
              'Shinsoku. Let it in if its page shows this code:',
              style: body,
            ),
            const SizedBox(height: 14),
            Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                decoration: BoxDecoration(
                  color: c.bg0,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.line),
                ),
                child: Text(
                  widget.code,
                  style: c.text
                      .monoSm(color: c.hi)
                      .copyWith(fontSize: 20, fontWeight: FontWeight.w600, letterSpacing: 2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Didn’t connect a browser just now? Turn it away.',
              style: c.text.uiBase(color: c.low).copyWith(fontSize: 12),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                SBtn(
                  kind: BtnKind.ghost,
                  onPressed: () => _answer(false),
                  child: const Text('Turn away'),
                ),
                const SizedBox(width: 8),
                SBtn(
                  kind: BtnKind.primary,
                  icon: Icons.check_rounded,
                  onPressed: () => _answer(true),
                  child: const Text('Let it in'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
