import 'package:material_ui/material_ui.dart';

import '../../providers/browser_provider.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../widgets/messages.dart';
import '../widgets/s_btn.dart';
import 'form_field.dart';

/// A site's own login box: who asks, and a name and password to send it.
/// Closing it leaves the site without an answer, and it shows what it shows
/// then.
Future<void> showAuthDialog(BuildContext context, BrowserNotifier b, AuthAsk ask) async {
  final typed = await showDialog<(String, String)>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.66),
    builder: (_) => _AuthDialog(ask: ask),
  );
  b.answerAuth(ask, user: typed?.$1, password: typed?.$2 ?? '');
}

class _AuthDialog extends StatefulWidget {
  const _AuthDialog({required this.ask});

  final AuthAsk ask;

  @override
  State<_AuthDialog> createState() => _AuthDialogState();
}

class _AuthDialogState extends State<_AuthDialog> {
  final _user = TextEditingController();
  final _password = TextEditingController();

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  void _send() => Navigator.pop(context, (_user.text, _password.text));

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final ask = widget.ask;
    return DialogPanel(
      title: 'Sign in to ${ask.host}',
      actions: [
        SBtn(
          kind: BtnKind.plain,
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        SBtn(kind: BtnKind.primary, onPressed: _send, child: const Text('Sign in')),
      ],
      children: [
        if (ask.again || !ask.secure) ...[
          const SizedBox(height: 8),
          Text(
            ask.again
                ? 'That name and password weren’t accepted.'
                : 'This connection isn’t encrypted: others on the network could read what you type.',
            style: c.text.uiBase(color: c.amber),
          ),
        ],
        const SizedBox(height: 14),
        Text('User name', style: c.text.fieldLabel()),
        const SizedBox(height: 6),
        BoxedField(controller: _user, hint: '', mono: false, autofocus: true),
        const SizedBox(height: 14),
        Text('Password', style: c.text.fieldLabel()),
        const SizedBox(height: 6),
        BoxedField(
          controller: _password,
          hint: '',
          mono: false,
          obscure: true,
          onSubmitted: (_) => _send(),
        ),
      ],
    );
  }
}
