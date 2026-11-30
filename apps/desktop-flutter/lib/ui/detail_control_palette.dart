import 'package:flutter/material.dart';

Color detailControlSurface(ColorScheme scheme) => scheme.surface.withValues(
  alpha: scheme.brightness == Brightness.dark ? .76 : .88,
);

ThemeData detailChoiceTheme(ThemeData theme) {
  final scheme = theme.colorScheme;
  final chipTheme = theme.chipTheme;
  final surface = detailControlSurface(scheme);
  final selectedSurface = Color.lerp(
    scheme.surface,
    scheme.primary,
    .10,
  )!.withValues(alpha: surface.a);
  final disabledInk = Color.lerp(scheme.onSurface, scheme.surface, .30)!;
  final disabledEdge = Color.lerp(scheme.primary, scheme.surface, .35)!;
  final ink = WidgetStateColor.resolveWith(
    (states) =>
        states.contains(WidgetState.disabled) ? disabledInk : scheme.onSurface,
  );
  final label = (chipTheme.labelStyle ?? theme.textTheme.labelLarge)?.copyWith(
    color: ink,
  );

  return theme.copyWith(
    // RawChip paints its ink on a canvas Material. Keep that canvas clear so
    // the chip fill composites over the artwork, not an opaque second layer.
    canvasColor: Colors.transparent,
    chipTheme: chipTheme.copyWith(
      backgroundColor: surface,
      disabledColor: surface,
      selectedColor: selectedSurface,
      secondarySelectedColor: selectedSurface,
      labelStyle: label,
      secondaryLabelStyle: (chipTheme.secondaryLabelStyle ?? label)?.copyWith(
        color: ink,
      ),
      side: WidgetStateBorderSide.resolveWith((states) {
        if (!states.contains(WidgetState.selected)) return BorderSide.none;
        return BorderSide(
          color: states.contains(WidgetState.disabled)
              ? disabledEdge
              : scheme.primary,
        );
      }),
    ),
  );
}
