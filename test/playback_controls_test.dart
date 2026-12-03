import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tvbox_flutter/player/playback_controls.dart';

void main() {
  late List<Duration> seeks;
  var toggles = 0;

  Future<void> showControls(
    WidgetTester tester, {
    int position = 6,
    int duration = 60,
    bool seekable = true,
    bool playing = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlaybackControls(
            position: Duration(seconds: position),
            duration: Duration(seconds: duration),
            seekable: seekable,
            playing: playing,
            onSeek: seeks.add,
            onToggle: () => toggles++,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  setUp(() {
    seeks = [];
    toggles = 0;
  });

  testWidgets('drag previews until release even as the clock advances', (
    tester,
  ) async {
    await showControls(tester);
    final slider = find.byType(Slider);
    final center = tester.getCenter(slider);
    final drag = await tester.startGesture(center);
    await drag.moveBy(const Offset(60, 0));
    await tester.pump();
    final preview = tester.widget<Slider>(slider).value;
    await showControls(tester, position: 7);
    expect(tester.widget<Slider>(slider).value, preview);
    expect(seeks, isEmpty);
    await drag.up();
    await tester.pump();
    expect(seeks.single.inMilliseconds, preview.round());
    expect(toggles, 0);
  });

  testWidgets('arrows seek ten seconds within media bounds while paused', (
    tester,
  ) async {
    await showControls(tester, playing: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await showControls(tester, position: 56, playing: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(seeks, [
      const Duration(seconds: 16),
      Duration.zero,
      const Duration(seconds: 60),
    ]);
    expect(toggles, 0);
    await tester.tap(find.byTooltip('继续'));
    await tester.pump();
    expect(toggles, 1);
  });

  testWidgets(
    'unknown duration or non-seekable input disables slider and arrows',
    (tester) async {
      for (final (duration, seekable) in [(0, true), (60, false)]) {
        await showControls(tester, duration: duration, seekable: seekable);
        expect(tester.widget<Slider>(find.byType(Slider)).onChanged, isNull);
        expect(find.text('不可跳转'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.tap(find.byTooltip('暂停'));
        await tester.pump();
      }
      expect(seeks, isEmpty);
      expect(toggles, 2);
    },
  );
}
