import 'package:material_ui/material_ui.dart';

import 'medea_theme.dart';

/// A section title with a thin 3px accent bar on the left and an optional
/// trailing action such as `View all ->`.
///
/// Example: `| Continue Watching            View all ->`
class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.trailingLabel,
    this.onTrailingTap,
    this.padding = EdgeInsets.zero,
  });

  /// Section label, e.g. `Continue Watching`.
  final String title;

  /// Optional trailing action label, e.g. `View all`.
  final String? trailingLabel;

  /// Invoked when the trailing action is tapped.
  final VoidCallback? onTrailingTap;

  /// Outer padding around the header row.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final accent = MedeaTheme.accentOf(context);
    final trailing = trailingLabel;

    return Padding(
      padding: padding,
      child: Row(
        children: <Widget>[
          Container(
            width: 3,
            height: 16,
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          if (trailing != null)
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: onTrailingTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      trailing,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: accent,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(Icons.arrow_forward_rounded, size: 14, color: accent),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
