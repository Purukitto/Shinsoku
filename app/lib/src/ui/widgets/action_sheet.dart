import 'package:material_ui/material_ui.dart';

import '../../theme/colors.dart';
import '../../theme/text_styles.dart';

/// One line of an [showActionSheet] sheet.
class SheetItem<T> {
  const SheetItem(
    this.value,
    this.label, {
    required this.icon,
    this.danger = false,
    this.checked,
    this.trailing,
  });

  final T value;
  final String label;
  final IconData icon;

  /// Drawn in the danger colour: it can't be undone.
  final bool danger;

  /// A setting this line turns on and off; null for an action.
  final bool? checked;

  /// Small text at the end of the line, such as a count.
  final String? trailing;
}

/// A phone's menu: a sheet from the bottom with a line of what it's about
/// ([title]) and a line for each of [items]; a null item draws a divider.
/// [tiles] stand side by side above them: what's wanted most often, with a
/// label of a word or two. Returns what was picked.
Future<T?> showActionSheet<T>(
  BuildContext context, {
  String? title,
  List<SheetItem<T>> tiles = const [],
  required List<SheetItem<T>?> items,
}) => showModalBottomSheet<T>(
  context: context,
  backgroundColor: context.colors.bg1,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheet) {
    final c = sheet.colors;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.9),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (title != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    title,
                    style: c.text.uiSm(color: c.low),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              if (tiles.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Row(
                    spacing: 6,
                    children: [for (final a in tiles) Expanded(child: _Tile(a))],
                  ),
                ),
                Container(height: 1, margin: const EdgeInsets.only(bottom: 4), color: c.line),
              ],
              for (final a in items)
                if (a == null)
                  Container(
                    height: 1,
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    color: c.line,
                  )
                else
                  InkWell(
                    onTap: () => Navigator.pop(sheet, a.value),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 52),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Row(
                        children: [
                          Icon(a.icon, size: 20, color: a.danger ? c.danger : c.mid),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Text(
                              a.label,
                              style: c.text.uiMd(color: a.danger ? c.danger : c.hi),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (a.trailing != null) ...[
                            const SizedBox(width: 12),
                            Text(a.trailing!, style: c.text.monoSm(color: c.low)),
                          ],
                          if (a.checked != null) ...[
                            const SizedBox(width: 12),
                            Icon(
                              a.checked! ? Icons.check_rounded : null,
                              size: 18,
                              color: c.accent,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  },
);

class _Tile extends StatelessWidget {
  const _Tile(this.item);

  final SheetItem<Object?> item;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final on = item.checked ?? false;
    return Semantics(
      button: true,
      selected: item.checked,
      child: InkWell(
        onTap: () => Navigator.pop(context, item.value),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          constraints: const BoxConstraints(minHeight: 60),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
          decoration: BoxDecoration(
            color: on ? c.bg3 : c.bg2,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: on ? c.lineHi : c.line),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(item.icon, size: 20, color: on ? c.accent : c.mid),
              const SizedBox(height: 5),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(item.label, style: c.text.uiSm(color: c.hi), maxLines: 1),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
