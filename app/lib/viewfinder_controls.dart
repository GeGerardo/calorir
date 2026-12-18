import 'package:material_ui/material_ui.dart';

import 'src/rust/api/camera.dart';

enum ViewerTray { palette, contrast, markers, camera, diagnostics }

extension PaletteLabel on Palette {
  String get label => switch (this) {
    Palette.inferno => 'Inferno',
    Palette.hot => 'Hot',
    Palette.jet => 'Jet',
    Palette.turbo => 'Turbo',
    Palette.gray => 'White-Hot',
    Palette.blackHot => 'Black-Hot',
  };

  String get description => switch (this) {
    Palette.inferno => 'Find bright highlights in mixed scenes',
    Palette.hot => 'Pick out the strongest signals in red and white',
    Palette.jet => 'Compare broad bands in a classic rainbow',
    Palette.turbo => 'Distinguish nearby tones with vivid colours',
    Palette.gray => 'Find bright targets on a darker background',
    Palette.blackHot => 'Find dark targets on a brighter background',
  };
}

class ViewfinderPanel extends StatelessWidget {
  const ViewfinderPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(8),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Material(
    color: const Color(0xf2181a1c),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: const BorderSide(color: Color(0xff444648)),
    ),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: padding, child: child),
  );
}

class ViewfinderAction extends StatelessWidget {
  const ViewfinderAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.selected = false,
    this.caption,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool selected;
  final String? caption;

  @override
  Widget build(BuildContext context) => IconButton(
    icon: caption == null
        ? Icon(icon)
        : SizedBox(
            width: 48,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon),
                const SizedBox(height: 2),
                Text(
                  caption!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10),
                ),
              ],
            ),
          ),
    tooltip: label,
    isSelected: selected,
    onPressed: onPressed,
    style: IconButton.styleFrom(
      minimumSize: caption == null ? const Size.square(48) : const Size(60, 56),
      padding: caption == null
          ? null
          : const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      backgroundColor: selected
          ? Theme.of(context).colorScheme.primaryContainer
          : null,
    ),
  );
}

class PaletteRamp extends StatelessWidget {
  const PaletteRamp({super.key, required this.lut, this.vertical = false});

  final List<Color>? lut;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final table = lut;
    return SizedBox(
      width: vertical ? 9 : double.infinity,
      height: vertical ? 76 : 8,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(3),
          color: const Color(0xff444648),
          gradient: table == null
              ? null
              : LinearGradient(
                  begin: vertical
                      ? Alignment.bottomCenter
                      : Alignment.centerLeft,
                  end: vertical ? Alignment.topCenter : Alignment.centerRight,
                  colors: table,
                ),
        ),
      ),
    );
  }
}
