import 'package:material_ui/material_ui.dart';

/// Collapsible technical details section kept closed by default so non-technical
/// homeowners only see plain Vietnamese copy on the main screen.
class TechnicalDetailsCard extends StatelessWidget {
  const TechnicalDetailsCard({
    super.key,
    required this.entries,
    this.tileKey,
  });

  final List<({String label, String value})> entries;
  final Key? tileKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final radius = BorderRadius.circular(16);
    return Card(
      child: Theme(
        data: theme.copyWith(
          dividerColor: colors.outlineVariant.withValues(alpha: 0),
        ),
        child: ExpansionTile(
          key: tileKey,
          tilePadding: const EdgeInsets.symmetric(horizontal: 16),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          shape: RoundedRectangleBorder(borderRadius: radius),
          collapsedShape: RoundedRectangleBorder(borderRadius: radius),
          leading: Icon(Icons.tune_rounded, color: colors.onSurfaceVariant),
          title: Text(
            'Chi tiết kỹ thuật',
            style: theme.textTheme.titleSmall?.copyWith(
              color: colors.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          children: [
            for (var i = 0; i < entries.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entries[i].label,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    Text(
                      entries[i].value,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurface,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
