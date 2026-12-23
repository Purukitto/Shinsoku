import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../models/off_peak.dart';
import '../../../platform.dart';
import '../../../providers/settings_provider.dart';
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../widgets/s_btn.dart';
import '../../widgets/s_toggle.dart';
import '../../widgets/volt_slider.dart';

// What the Add dialog and the dialog for several links both show.

/// The request headers a new download sends, as name and value fields; tells
/// its listeners when a row comes or goes, or its text changes.
class HeaderList extends ChangeNotifier {
  final _rows = <(TextEditingController, TextEditingController)>[];

  int get length => _rows.length;

  void add() {
    final row = (TextEditingController(), TextEditingController());
    row.$1.addListener(notifyListeners);
    row.$2.addListener(notifyListeners);
    _rows.add(row);
    notifyListeners();
  }

  /// A row for each of [headers], as a browser's download brings them.
  void addAll(Iterable<(String, String)> headers) {
    for (final (name, value) in headers) {
      add();
      _rows.last.$1.text = name;
      _rows.last.$2.text = value;
    }
  }

  void removeAt(int i) {
    final (name, value) = _rows.removeAt(i);
    name.dispose();
    value.dispose();
    notifyListeners();
  }

  /// The headers filled in, trimmed; a row with no name is left out.
  List<(String, String)> collect() => [
    for (final (name, value) in _rows)
      if (name.text.trim().isNotEmpty) (name.text.trim(), value.text.trim()),
  ];

  @override
  void dispose() {
    for (final (name, value) in _rows) {
      name.dispose();
      value.dispose();
    }
    super.dispose();
  }
}

/// "Request headers": a row for each of [headers], and a button for another.
class HeaderFields extends StatelessWidget {
  const HeaderFields({super.key, required this.headers});

  final HeaderList headers;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListenableBuilder(
      listenable: headers,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Request headers', style: c.text.fieldLabel()),
          const SizedBox(height: 4),
          Text(
            'Sent with every request — e.g. Cookie, Referer, Authorization.',
            style: c.text.monoSm(color: c.low).copyWith(fontSize: 11),
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < headers.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    flex: 4,
                    child: SmallField(controller: headers._rows[i].$1, hint: 'Header'),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 6,
                    child: SmallField(controller: headers._rows[i].$2, hint: 'Value'),
                  ),
                  const SizedBox(width: 2),
                  SIconBtn(
                    icon: Icons.close_rounded,
                    size: 34,
                    tooltip: 'Remove',
                    onPressed: () => headers.removeAt(i),
                  ),
                ],
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: SBtn(
              kind: BtnKind.ghost,
              size: BtnSize.sm,
              icon: Icons.add_rounded,
              onPressed: headers.add,
              child: const Text('Add header'),
            ),
          ),
        ],
      ),
    );
  }
}

/// A one-line field in the mono font, for header names, values and digests.
class SmallField extends StatelessWidget {
  const SmallField({super.key, required this.controller, required this.hint});

  final TextEditingController controller;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      height: isTouch(context) ? touchTarget : 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.input,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: TextField(
        controller: controller,
        style: c.text.monoBase().copyWith(fontSize: 12),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: c.text.monoBase(color: c.low).copyWith(fontSize: 12),
          border: InputBorder.none,
          isDense: true,
          contentPadding: EdgeInsets.zero,
        ),
      ),
    );
  }
}

/// How many connections each download opens: beside its label, or below it on
/// a phone.
class ConnectionsField extends StatelessWidget {
  const ConnectionsField({super.key, required this.value, required this.onChanged});

  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = Text(
      'Parallel connections',
      style: c.text.uiBase(color: c.mid).copyWith(fontSize: 13),
    );
    final slider = VoltSlider(value: value, min: 1, max: 16, onChanged: onChanged, suffix: '×');
    if (isCompact(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [label, const SizedBox(height: 8), slider],
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        label,
        SizedBox(width: 230, child: slider),
      ],
    );
  }
}

/// "Schedule for off-peak", and when on, when that next is.
class ScheduleField extends ConsumerWidget {
  const ScheduleField({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                'Schedule for off-peak',
                style: c.text.uiBase(color: c.mid).copyWith(fontSize: 13),
              ),
            ),
            SToggle(value: value, onChanged: onChanged),
          ],
        ),
        if (value) ...[
          const SizedBox(height: 4),
          Text(
            scheduleHint(ref.watch(settingsProvider.select((s) => s.offPeakHours)), DateTime.now()),
            style: c.text.monoSm(color: c.low).copyWith(fontSize: 11),
          ),
        ],
      ],
    );
  }
}

/// The line that opens and closes the Advanced part of a dialog; says "Set"
/// while closed over something filled in.
class AdvancedToggle extends StatelessWidget {
  const AdvancedToggle({super.key, required this.open, required this.set, required this.onTap});

  final bool open;
  final bool set;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: isTouch(context) ? 13 : 4),
        child: Row(
          children: [
            Icon(
              open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 18,
              color: c.mid,
            ),
            const SizedBox(width: 6),
            Text('Advanced', style: c.text.uiBase(color: c.mid).copyWith(fontSize: 13)),
            const Spacer(),
            if (!open && set) Text('Set', style: c.text.uiSm(color: c.accent)),
          ],
        ),
      ),
    );
  }
}
