import 'package:material_ui/material_ui.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../../models/download_item.dart';

/// The colour a kind of file is drawn in: its extension's letters on the chip.
Color typeTint(SColors c, FileType type) => switch (type) {
  FileType.video => c.accent,
  FileType.archive => c.accentEnd,
  FileType.app => c.accentStart,
  FileType.audio => c.mint,
  FileType.image => c.soft,
  FileType.doc => c.soft,
  FileType.iso => c.accentStart,
  _ => c.mid,
};

String _ext(String name) {
  final parts = name.split('.');
  if (parts.length < 2) return 'FILE';
  return parts.last.toUpperCase().substring(0, parts.last.length.clamp(0, 4));
}

/// A file's extension in a small tile, tinted by its kind.
class ExtChip extends StatelessWidget {
  const ExtChip({
    super.key,
    required this.name,
    required this.type,
    this.size = 30,
    this.active = false,
    this.radius,
  });

  final String name;
  final FileType type;
  final double size;

  /// Kept for callers; the chip no longer changes while downloading.
  final bool active;
  final double? radius;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.bg2,
        borderRadius: BorderRadius.circular(radius ?? size * 0.24),
        border: Border.all(color: c.line),
      ),
      // shrinks into the tile with large text
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            _ext(name),
            style: c.text
                .monoBase(color: typeTint(c, type))
                .copyWith(fontSize: (size * 0.3).clamp(8.5, 14), fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }
}
