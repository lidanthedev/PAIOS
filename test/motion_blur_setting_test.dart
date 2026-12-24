import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/main.dart' show MotionBlurScope;
import 'package:geminilocal/pages/settings.dart';
import 'package:geminilocal/storage/app_config.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:m3x_chat/m3x_chat.dart' show ChatThoughtsBlock;
import 'package:m3x_ui/m3x_ui.dart'
    show MotionBlurContainer, MotionBlurSettings;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// True when any MotionBlurContainer under [scope] is currently blurring.
bool _isBlurring(WidgetTester tester, Finder scope) {
  final filters = find.descendant(
    of: find.descendant(of: scope, matching: find.byType(MotionBlurContainer)),
    matching: find.byType(ImageFiltered),
  );
  return tester
      .widgetList<ImageFiltered>(filters)
      .any((filter) => filter.enabled);
}

/// Flings [target] and reports whether blur showed up on any frame.
Future<bool> _flingAndWatch(
  WidgetTester tester,
  Finder target,
  Finder scope, {
  Offset offset = const Offset(0, -600),
}) async {
  var sawBlur = false;
  await tester.fling(target, offset, 4000);
  for (var i = 0; i < 20; i++) {
    // Velocity uses the wall clock, so let a little real time pass per frame.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 3)),
    );
    await tester.pump(const Duration(milliseconds: 16));
    sawBlur = sawBlur || _isBlurring(tester, scope);
  }
  await tester.pumpAndSettle();
  return sawBlur;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MotionBlurSettings (vendored m3x_ui patch)', () {
    Widget scroller({
      required bool? enabled,
      bool disableAnimations = false,
      Key? childKey,
    }) {
      final Widget list = CustomScrollView(
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: MotionBlurContainer(
              child: Column(
                key: childKey,
                children: List<Widget>.generate(
                  80,
                  (i) => SizedBox(height: 60, child: Text('Row $i')),
                ),
              ),
            ),
          ),
        ],
      );
      return MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(400, 800),
            disableAnimations: disableAnimations,
          ),
          child: Scaffold(
            body: enabled == null
                ? list
                : MotionBlurSettings(enabled: enabled, child: list),
          ),
        ),
      );
    }

    final scope = find.byType(Scaffold);

    testWidgets('no ancestor keeps legacy behaviour (blur on)', (tester) async {
      await tester.pumpWidget(scroller(enabled: null));
      expect(await _flingAndWatch(tester, find.text('Row 1'), scope), isTrue);
    });

    testWidgets('enabled: true blurs during a fast fling', (tester) async {
      await tester.pumpWidget(scroller(enabled: true));
      expect(await _flingAndWatch(tester, find.text('Row 1'), scope), isTrue);
    });

    testWidgets('enabled: false never blurs', (tester) async {
      await tester.pumpWidget(scroller(enabled: false));
      expect(await _flingAndWatch(tester, find.text('Row 1'), scope), isFalse);
    });

    testWidgets('system "remove animations" overrides enabled: true', (
      tester,
    ) async {
      await tester.pumpWidget(scroller(enabled: true, disableAnimations: true));
      expect(await _flingAndWatch(tester, find.text('Row 1'), scope), isFalse);
    });

    testWidgets(
      'turning blur off mid-fling clears it at once and keeps the child mounted',
      (tester) async {
        final childKey = GlobalKey();
        await tester.pumpWidget(scroller(enabled: true, childKey: childKey));
        final childElement = childKey.currentContext;

        await tester.fling(find.text('Row 1'), const Offset(0, -600), 4000);
        var blurred = false;
        for (var i = 0; i < 20 && !blurred; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 3)),
          );
          await tester.pump(const Duration(milliseconds: 16));
          blurred = _isBlurring(tester, scope);
        }
        expect(blurred, isTrue, reason: 'precondition: fling should blur');

        await tester.pumpWidget(scroller(enabled: false, childKey: childKey));
        expect(_isBlurring(tester, scope), isFalse);
        expect(
          identical(childKey.currentContext, childElement),
          isTrue,
          reason: 'toggling must not remount the scrolled content',
        );
        await tester.pumpAndSettle();
        expect(_isBlurring(tester, scope), isFalse);
      },
    );

    testWidgets('covers MotionBlurContainer built inside m3x_chat', (
      tester,
    ) async {
      Widget thoughts(bool enabled) => MaterialApp(
        home: Scaffold(
          body: MotionBlurSettings(
            enabled: enabled,
            child: ChatThoughtsBlock(
              thoughts: List<String>.generate(
                200,
                (i) => 'Thought $i',
              ).join('\n'),
            ),
          ),
        ),
      );
      final inner = find.descendant(
        of: find.byType(ChatThoughtsBlock),
        matching: find.byType(SingleChildScrollView),
      );

      await tester.pumpWidget(thoughts(false));
      await tester.tap(find.byType(ChatThoughtsBlock));
      await tester.pumpAndSettle();
      expect(inner, findsOneWidget);
      expect(
        await _flingAndWatch(
          tester,
          inner,
          scope,
          offset: const Offset(0, -200),
        ),
        isFalse,
      );

      await tester.pumpWidget(thoughts(true));
      await tester.pumpAndSettle();
      expect(
        await _flingAndWatch(
          tester,
          inner,
          scope,
          offset: const Offset(0, -200),
        ),
        isTrue,
      );
    });
  });

  group('Motion blur app setting', () {
    late Directory tempDir;
    const localAiChannel = MethodChannel('flutter_local_ai');
    late Map<String, dynamic> enTranslations;

    setUpAll(() async {
      final raw = await rootBundle.loadString('assets/translations/en.json');
      enTranslations = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    });

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = await Directory.systemTemp.createTemp('paios_motion_blur_');
      Hive.init(tempDir.path);
      await Hive.openBox('paios_storage');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(localAiChannel, (call) async => null);
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(localAiChannel, null);
      await Hive.close();
      await Hive.deleteFromDisk();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    /// Simulates an app restart: close Hive, reopen from disk, fresh config.
    Future<AppConfig> coldStart() async {
      await Hive.close();
      Hive.init(tempDir.path);
      await Hive.openBox('paios_storage');
      final config = AppConfig(notifyEngine: () {});
      await config.initFromHive();
      return config;
    }

    test('defaults to OFF on a fresh install', () async {
      expect((await coldStart()).motionBlurEnabled, isFalse);
    });

    test(
      'defaults to OFF for an existing install with no saved preference',
      () async {
        final box = Hive.box('paios_storage');
        await box.put('firstLaunch', false);
        await box.put('settings_user_updated', true);
        await box.put('enableMesh', true);
        expect((await coldStart()).motionBlurEnabled, isFalse);
      },
    );

    test('enabled and disabled choices survive a restart', () async {
      final config = AppConfig(notifyEngine: () {});
      await config.initFromHive();

      await config.setMotionBlurEnabled(true);
      expect(Hive.box('paios_storage').get('motionBlurEnabled'), isTrue);
      expect((await coldStart()).motionBlurEnabled, isTrue);

      final restarted = await coldStart();
      await restarted.setMotionBlurEnabled(false);
      expect((await coldStart()).motionBlurEnabled, isFalse);
    });

    testWidgets(
      'Settings switch applies immediately app-wide and persists across restart',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(400, 800);
        addTearDown(tester.view.reset);

        Future<AIEngine> bootEngine() async {
          final engine = AIEngine();
          engine.dict.locale = 'en';
          engine.dict.dictionary = {'en': enTranslations};
          engine.config.firstLaunch = false;
          engine.appStarted = true;
          await tester.runAsync(engine.config.initFromHive);
          return engine;
        }

        Widget app(AIEngine engine) => ChangeNotifierProvider<AIEngine>.value(
          value: engine,
          child: MaterialApp(
            builder: (context, child) => MotionBlurScope(child: child!),
            home: const SettingsPage(),
          ),
        );

        final scope = find.byType(SettingsPage);
        final list = find.byKey(const ValueKey('settings_master_scaffold'));
        final title = enTranslations['settings_motion_blur'] as String;
        final row = find.text(title);
        Switch switchOf() => tester.widget<Switch>(
          find.descendant(
            of: find.ancestor(of: row, matching: find.byType(InkWell)).first,
            matching: find.byType(Switch),
          ),
        );

        final engine = await bootEngine();
        addTearDown(engine.dispose);
        await tester.pumpWidget(app(engine));
        await tester.pumpAndSettle();

        // Default OFF: switch off, settings list never blurs.
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        expect(switchOf().value, isFalse);
        expect(await _flingAndWatch(tester, list, scope), isFalse);

        // Turn ON: applies without restart.
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(row);
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pumpAndSettle();
        expect(engine.motionBlurEnabled, isTrue);
        expect(switchOf().value, isTrue);
        expect(Hive.box('paios_storage').get('motionBlurEnabled'), isTrue);
        expect(await _flingAndWatch(tester, list, scope), isTrue);

        // Cold start: a new engine reads the saved ON.
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await Hive.close();
          Hive.init(tempDir.path);
          await Hive.openBox('paios_storage');
        });
        final restarted = await bootEngine();
        addTearDown(restarted.dispose);
        expect(restarted.motionBlurEnabled, isTrue);
        await tester.pumpWidget(app(restarted));
        await tester.pumpAndSettle();

        // Turn OFF again: blur stops immediately.
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        expect(switchOf().value, isTrue);
        await tester.runAsync(() async {
          await tester.tap(row);
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pumpAndSettle();
        expect(restarted.motionBlurEnabled, isFalse);
        expect(Hive.box('paios_storage').get('motionBlurEnabled'), isFalse);
        expect(await _flingAndWatch(tester, list, scope), isFalse);
      },
    );
  });
}
