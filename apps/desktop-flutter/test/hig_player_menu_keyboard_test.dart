import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/player_context_menu.dart';
import 'package:webhtv_pc/ui/player_overlay.dart';
import 'package:webhtv_pc/ui/theme.dart';

void main() {
  for (final dropdown in [false, true]) {
    testWidgets(
      'menu dismissal preserves newer modal focus (dropdown=$dropdown)',
      (tester) async {
        var opened = false;
        final input = FocusNode();
        addTearDown(input.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.dark),
            home: StatefulBuilder(
              builder: (context, update) {
                void showInput() {
                  update(() => opened = false);
                  showDialog<void>(
                    context: context,
                    builder: (_) => AlertDialog(
                      content: TextField(focusNode: input, autofocus: true),
                    ),
                  );
                }

                return Scaffold(
                  body: Stack(
                    children: [
                      if (dropdown)
                        Center(
                          child: PlayerGlassDropdown<int>(
                            value: 1,
                            items: const [
                              DropdownMenuItem(value: 1, child: Text('Rate')),
                            ],
                            onChanged: (_) => showInput(),
                          ),
                        )
                      else
                        TextButton(
                          onPressed: () => update(() => opened = true),
                          child: const Text('Open'),
                        ),
                      if (opened)
                        PlayerContextMenu(
                          anchor: const Offset(20, 60),
                          viewport: const Size(800, 600),
                          onDismiss: () => update(() => opened = false),
                          sections: [
                            PlayerMenuSection(
                              title: 'Group',
                              items: [
                                PlayerMenuItem(
                                  id: 'input',
                                  label: 'Input',
                                  onSelect: showInput,
                                ),
                              ],
                            ),
                          ],
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
        await tester.tap(find.text(dropdown ? 'Rate' : 'Open'));
        await tester.pumpAndSettle();
        if (!dropdown) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pumpAndSettle();
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(input.hasPrimaryFocus, isTrue);
        await tester.pump(const Duration(seconds: 1));
        expect(input.hasPrimaryFocus, isTrue);
      },
    );
  }

  testWidgets(
    'externally disabled rate trigger remains unfocusable after closing',
    (tester) async {
      var enabled = true;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return Scaffold(
                body: PlayerGlassDropdown<int>(
                  value: 1,
                  items: const [
                    DropdownMenuItem(value: 1, child: Text('Rate')),
                  ],
                  onChanged: enabled ? (_) {} : null,
                ),
              );
            },
          ),
        ),
      );
      await tester.tap(find.text('Rate'));
      await tester.pumpAndSettle();
      update(() => enabled = false);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<PopupMenuButton<int>>(find.byType(PopupMenuButton<int>))
            .enabled,
        isFalse,
      );
      expect(find.byType(MenuItemButton), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'menu keys traverse enabled rows and nested flyouts without leakage',
    (tester) async {
      var selected = 0;
      var leaked = 0;
      var opened = false;
      late StateSetter update;
      final trigger = FocusNode();
      addTearDown(trigger.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.keyM): () =>
                      leaked++,
                  const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                      leaked++,
                },
                child: Scaffold(
                  body: Stack(
                    children: [
                      TextButton(
                        focusNode: trigger,
                        autofocus: true,
                        onPressed: () => update(() => opened = true),
                        child: const Text('Open'),
                      ),
                      if (opened)
                        PlayerContextMenu(
                          anchor: const Offset(20, 60),
                          viewport: const Size(800, 600),
                          onDismiss: () => update(() => opened = false),
                          sections: [
                            PlayerMenuSection(
                              title: 'Group',
                              items: [
                                PlayerMenuItem(
                                  id: 'disabled',
                                  label: 'Disabled',
                                  enabled: false,
                                ),
                                PlayerMenuItem(
                                  id: 'first',
                                  label: 'First',
                                  onSelect: () => selected++,
                                ),
                                PlayerMenuItem(
                                  id: 'branch',
                                  label: 'Branch',
                                  children: [
                                    PlayerMenuItem(
                                      id: 'child-disabled',
                                      label: 'Child disabled',
                                      enabled: false,
                                    ),
                                    PlayerMenuItem(
                                      id: 'deep',
                                      label: 'Deep',
                                      children: [
                                        PlayerMenuItem(
                                          id: 'leaf',
                                          label: 'Leaf',
                                          onSelect: () => selected += 10,
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      bool focused(String label) {
        final row = tester.widget<InkWell>(
          find
              .ancestor(of: find.text(label), matching: find.byType(InkWell))
              .first,
        );
        return row.focusNode?.hasPrimaryFocus ?? false;
      }

      expect(focused('Group'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(focused('First'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(
        focused('Branch'),
        isTrue,
        reason: FocusManager.instance.primaryFocus.toString(),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(focused('Deep'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(focused('Leaf'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(selected, 10);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(focused('Deep'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(focused('Branch'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(focused('First'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      expect(selected, 11);
      expect(leaked, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerContextMenu), findsNothing);
      expect(trigger.hasPrimaryFocus, isTrue);
    },
  );
}
