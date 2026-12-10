import 'dart:async';

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';

import '../icons/tavli_icons.dart';
import '../motion/motion.dart';
import '../theme/tavli_colors.dart';
import '../tokens.dart';

/// Grupisana lista: jedna kartica (radijus 16, ivica 1 px) sa redovima i
/// razdelnicima od 1 px između njih.
///
/// Redovi ([TavliListRow], `TavliCheckRow`, `TavliSwitchRow`) nemaju svoju
/// pozadinu ni radijus; red koji stoji sam stavlja se u grupu sa jednim
/// redom.
class TavliListGroup extends StatelessWidget {
  const TavliListGroup({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final x = TavliColors.of(context);
    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(TavliRadius.field),
        side: BorderSide(color: x.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, row) in children.indexed) ...[
            if (i > 0) TavliDivider(color: x.line),
            row,
          ],
        ],
      ),
    );
  }
}

/// Razdelnik: 1 px, boja ivice iz teme. [vertical] ga uspravlja (između
/// liste i detalja na računaru).
class TavliDivider extends StatelessWidget {
  const TavliDivider({super.key, this.color, this.vertical = false});

  final Color? color;
  final bool vertical;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: vertical ? 1 : null,
    height: vertical ? null : 1,
    child: ColoredBox(color: color ?? TavliColors.of(context).line),
  );
}

const double _minimumRemoveWidth = 96;
const double _removeIconSize = 18;

/// Red liste: naziv levo, količina desno („1,5 kg“); bez količine samo
/// naziv. Visina najmanje 52.
///
/// - [leading]: npr. `TavliThumbnail.row` ili `TavliAvatar`.
/// - [showChevron]: strelica desno kada dodir otvara detalj.
/// - [onRemove]: prevlačenje ulevo otkriva crveno dugme „Ukloni“ sa kantom;
///   čitač ekrana dobija istu akciju.
/// - [trailing]: radnje desno (npr. „Proveri“ i „Obriši ključ“).
/// - [destructive]: naziv i ikonica u boji greške („Obriši nalog“).
class TavliListRow extends StatefulWidget {
  const TavliListRow({
    super.key,
    required this.title,
    this.subtitle,
    this.quantity,
    this.leading,
    this.onTap,
    this.showChevron = false,
    this.onRemove,
    this.fullSwipeToRemove = false,
    this.removeLabel = 'Ukloni',
    this.trailing,
    this.destructive = false,
  });

  final String title;

  /// Drugi red ispod naziva, npr. „35 min · 4 porcije“.
  final String? subtitle;

  /// Količina desno; `null` ili prazno znači samo naziv.
  final String? quantity;
  final Widget? leading;
  final VoidCallback? onTap;
  final bool showChevron;
  final VoidCallback? onRemove;

  /// Otpuštanje posle prevlačenja dužeg od pola ekrana poziva [onRemove].
  final bool fullSwipeToRemove;
  final String removeLabel;

  /// Dugmad desno od naziva; ne stapaju se sa redom za čitač ekrana.
  final Widget? trailing;

  /// Nepovratna radnja: naziv i ikonica u [ColorScheme.error].
  final bool destructive;

  @override
  State<TavliListRow> createState() => _TavliListRowState();
}

class _TavliListRowState extends State<TavliListRow>
    with SingleTickerProviderStateMixin {
  // Pomeraj reda u pikselima. Nula znači da je dugme zatvoreno.
  late final _reveal = AnimationController.unbounded(
    vsync: this,
    duration: TavliMotion.feedback,
  );
  double? _dragStartReveal;
  double _dragDistance = 0;

  @override
  void didUpdateWidget(TavliListRow old) {
    super.didUpdateWidget(old);
    if (widget.onRemove == null) _reveal.value = 0;
  }

  @override
  void dispose() {
    _reveal.dispose();
    super.dispose();
  }

  void _startDrag(DragStartDetails _) {
    _reveal.stop();
    _dragStartReveal = _reveal.value;
    _dragDistance = 0;
  }

  void _drag(DragUpdateDetails d, double removeWidth) {
    final dx = Directionality.of(context) == TextDirection.rtl
        ? -d.primaryDelta!
        : d.primaryDelta!;
    final start = _dragStartReveal;
    if (start != null) {
      _dragDistance -= dx;
      _reveal.value = (start + _dragDistance).clamp(
        0.0,
        MediaQuery.sizeOf(context).width,
      );
    } else {
      _reveal.value = (_reveal.value - dx).clamp(0.0, removeWidth);
    }
  }

  void _settle(DragEndDetails d, double removeWidth) {
    if (widget.fullSwipeToRemove) {
      final start = _dragStartReveal;
      _dragStartReveal = null;
      if (start == null) return;
      if (_dragDistance > MediaQuery.sizeOf(context).width / 2) {
        _remove();
      } else {
        final startedOpen = start > removeWidth / 2;
        final open = _dragDistance > 0 || (_dragDistance == 0 && startedOpen);
        _animate(open ? removeWidth : 0);
      }
      return;
    }
    final v = d.primaryVelocity ?? 0;
    final open = v.abs() > 300 ? v < 0 : _reveal.value > removeWidth / 2;
    _animate(open ? removeWidth : 0);
  }

  void _cancelDrag(double removeWidth) {
    final start = _dragStartReveal;
    _dragStartReveal = null;
    if (start != null) _animate(start > removeWidth / 2 ? removeWidth : 0);
  }

  void _animate(double target) {
    if (reduceMotion(context)) {
      _reveal.value = target;
    } else {
      unawaited(
        target == 0 ? _reveal.animateBack(0) : _reveal.animateTo(target),
      );
    }
  }

  void _remove() {
    _animate(0);
    widget.onRemove?.call();
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final quantity = widget.quantity;
    final subtitle = widget.subtitle;
    final hasQuantity = quantity != null && quantity.isNotEmpty;
    final titleColor = widget.destructive ? c.error : c.onSurface;
    final leading = widget.leading;
    final trailing = widget.trailing;

    final row = Material(
      color: c.surface,
      child: InkWell(
        onTap: widget.onTap == null
            ? null
            : () {
                if (_reveal.value > 0) {
                  _animate(0);
                } else {
                  widget.onTap!();
                }
              },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: TavliSpacing.medium,
              vertical: TavliSpacing.small,
            ),
            child: Row(
              children: [
                if (leading != null) ...[
                  IconTheme.merge(
                    data: IconThemeData(
                      size: 22,
                      color: widget.destructive ? c.error : c.onSurfaceVariant,
                    ),
                    child: leading,
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.title,
                        style: t.bodyLarge?.copyWith(
                          fontSize: 16,
                          height: 1.35,
                          color: titleColor,
                        ),
                      ),
                      if (subtitle != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            subtitle,
                            style: t.bodyMedium?.copyWith(
                              fontSize: 14,
                              height: 1.4,
                              color: c.onSurfaceVariant,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (hasQuantity) ...[
                  const SizedBox(width: TavliSpacing.small),
                  Text(
                    quantity,
                    style: t.bodyMedium?.copyWith(
                      fontSize: 15,
                      height: 1.35,
                      color: c.onSurfaceVariant,
                    ),
                  ),
                ],
                if (trailing != null) ...[const SizedBox(width: 4), trailing],
                if (widget.showChevron) ...[
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 22,
                    color: c.onSurfaceVariant,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    final onRemove = widget.onRemove;
    // Red sa sopstvenim dugmadima ostaje razdvojen, da čitač ekrana
    // pročita i dodirne svako dugme posebno.
    if (trailing != null && onRemove == null) return row;
    if (onRemove == null) return MergeSemantics(child: row);

    final removeLabelStyle = (t.labelLarge ?? const TextStyle()).copyWith(
      color: c.onError,
      fontSize: 15,
      fontWeight: FontWeight.w700,
    );
    final labelWidth = TextPainter.computeWidth(
      text: TextSpan(text: widget.removeLabel, style: removeLabelStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    final removeWidth = (labelWidth + _removeIconSize + TavliSpacing.small * 3)
        .ceilToDouble()
        .clamp(_minimumRemoveWidth, double.infinity);

    void cancelDrag() => _cancelDrag(removeWidth);

    final swipeRow = GestureDetector(
      dragStartBehavior: widget.fullSwipeToRemove
          ? DragStartBehavior.down
          : DragStartBehavior.start,
      onHorizontalDragStart: widget.fullSwipeToRemove ? _startDrag : null,
      onHorizontalDragUpdate: (details) => _drag(details, removeWidth),
      onHorizontalDragEnd: (details) => _settle(details, removeWidth),
      onHorizontalDragCancel: widget.fullSwipeToRemove ? cancelDrag : null,
      child: Stack(
        children: [
          if (widget.fullSwipeToRemove)
            Positioned.fill(child: ColoredBox(color: c.error)),
          Positioned.fill(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: _RemoveAction(
                label: widget.removeLabel,
                labelStyle: removeLabelStyle,
                width: removeWidth,
                onPressed: _remove,
              ),
            ),
          ),
          AnimatedBuilder(
            animation: _reveal,
            builder: (context, child) => Transform.translate(
              offset: Offset(
                (Directionality.of(context) == TextDirection.rtl ? 1 : -1) *
                    _reveal.value,
                0,
              ),
              child: child,
            ),
            child: row,
          ),
        ],
      ),
    );
    return MergeSemantics(
      child: Semantics(
        customSemanticsActions: {
          CustomSemanticsAction(label: widget.removeLabel): _remove,
        },
        // Flutter može da pozove onEnd i kad je započeti gest otkazan.
        child: widget.fullSwipeToRemove
            ? Listener(onPointerCancel: (_) => cancelDrag(), child: swipeRow)
            : swipeRow,
      ),
    );
  }
}

class _RemoveAction extends StatelessWidget {
  const _RemoveAction({
    required this.label,
    required this.labelStyle,
    required this.width,
    required this.onPressed,
  });

  final String label;
  final TextStyle labelStyle;
  final double width;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: SizedBox(
        width: width,
        height: double.infinity,
        child: Material(
          color: c.error,
          child: InkWell(
            onTap: onPressed,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: TavliSpacing.small,
              children: [
                TavliIcon(
                  TavliIcons.delete,
                  size: _removeIconSize,
                  color: c.onError,
                ),
                Text(label, style: labelStyle),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
