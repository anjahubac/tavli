import 'package:material_ui/material_ui.dart';

import '../theme/tavli_colors.dart';
import '../theme/tavli_status_colors.dart';
import '../tokens.dart';

/// Jedan alergen u redu [TavliAllergenTags].
typedef TavliAllergenTag = ({String label, bool isOwn});

/// Red „Alergeni“ na receptu (predlog A/B/C koji je Anja odobrila
/// 10.12.2026): naziv reda, oznake samo za čitanje i opciona napomena ispod.
///
/// Oznaka je visoka najmanje 28, radijus 10 i tekst 13 podebljan, kao oznake
/// recepta na platnu. Alergen sa liste korisnika (`isOwn`)
/// je u boji upozorenja, ostali su neutralni. Bez oznaka i bez [note] piše
/// „Nema poznatih alergena“.
class TavliAllergenTags extends StatelessWidget {
  const TavliAllergenTags({
    super.key,
    required this.tags,
    this.note,
    this.title = 'Alergeni',
  });

  final List<TavliAllergenTag> tags;

  /// Npr. „Podaci o alergenima nisu potpuni…“.
  final String? note;
  final String title;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final note = this.note;
    final muted = t.bodySmall?.copyWith(
      fontSize: 13,
      height: 1.4,
      color: c.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Wrap(
          spacing: TavliSpacing.small,
          runSpacing: TavliSpacing.small,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 2),
              child: Text(
                title,
                style: t.labelLarge?.copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: c.onSurfaceVariant,
                ),
              ),
            ),
            for (final tag in tags) _Tag(tag),
            if (tags.isEmpty && note == null)
              Text('Nema poznatih alergena', style: muted),
          ],
        ),
        if (note != null) Text(note, style: muted),
      ],
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.tag);

  final TavliAllergenTag tag;

  @override
  Widget build(BuildContext context) {
    final x = TavliColors.of(context);
    final warning = TavliStatusColors.of(context).warning;
    final (bg, fg) = tag.isOwn
        ? (warning.background, warning.foreground)
        : (
            Color.lerp(x.bg, x.line, 0.5)!,
            Theme.of(context).colorScheme.onSurface,
          );
    return Semantics(
      label: tag.isOwn ? '${tag.label}, tvoj alergen' : tag.label,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(TavliRadius.chip),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 28),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                tag.label,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  height: 1.25,
                  color: fg,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
