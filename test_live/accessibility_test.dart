// Opens every screen of the app with real data from the local Supabase stack
// on a narrow phone with very large text, and checks what Flutter can check by
// itself: nothing overflows, buttons are 48 pixels, everything that can be
// tapped has a label, and text stands out from its background. This does not
// replace trying TalkBack and VoiceOver on phones.
//
//   python3 scripts/verify_journey.py --accounts-file build/accounts.json
//   BQ_ACCOUNTS=build/accounts.json flutter test test_live
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:bakequote_mobile/app/app.dart';
import 'package:bakequote_mobile/core/config/backend_config.dart';
import 'package:bakequote_mobile/features/auth/application/auth_controller.dart';
import 'package:bakequote_mobile/features/auth/data/supabase_auth_repository.dart';
import 'package:bakequote_mobile/features/communication/application/live_updates.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

double _contrast(Color a, Color b) {
  final x = a.computeLuminance() + .05, y = b.computeLuminance() + .05;
  return x > y ? x / y : y / x;
}

/// Texts whose colour is too close to the colour behind them (WCAG AA), and
/// words that did not fit on a line.
Future<List<String>> weakTexts(WidgetTester tester) async {
  final view = tester.binding.renderViews.first;
  final size = view.size;
  final pixels = (await tester.runAsync(() async {
    final image = await (view.debugLayer! as OffsetLayer).toImage(
      Offset.zero & size,
    );
    final data = await image.toByteData();
    image.dispose();
    return data;
  }))!;
  final weak = <String>[];
  for (final element in find.byType(RichText).hitTestable().evaluate()) {
    final paragraph = element.renderObject! as RenderParagraph;
    final box = MatrixUtils.transformRect(
      paragraph.getTransformTo(null),
      Offset.zero & paragraph.size,
    ).intersect(Offset.zero & size);
    if (box.width < 1 || box.height < 1) continue;
    final counts = <int, int>{};
    for (
      var y = box.top.floor();
      y < box.bottom.ceil() && y < size.height;
      y++
    ) {
      for (
        var x = box.left.floor();
        x < box.right.ceil() && x < size.width;
        x++
      ) {
        final color = pixels.getUint32((y * size.width.toInt() + x) * 4);
        counts[color] = (counts[color] ?? 0) + 1;
      }
    }
    // Letters of one word on two lines are hard to read.
    final shown = paragraph.text.toPlainText();
    for (final word in RegExp('[A-Za-z]{3,}').allMatches(shown)) {
      final lines = paragraph
          .getBoxesForSelection(
            TextSelection(baseOffset: word.start, extentOffset: word.end),
          )
          .map((box) => box.top.round())
          .toSet();
      final code = RegExp(r'[@\d]').hasMatch(
        shown
            .substring(shown.lastIndexOf(RegExp(r'\s'), word.start) + 1)
            .split(RegExp(r'\s'))
            .first,
      );
      if (lines.length > 1 && !code) weak.add('[broken word] "${word[0]}"');
    }
    final rgba = counts.entries.reduce((a, b) => a.value > b.value ? a : b).key;
    final behind = Color((0xFF << 24) | (rgba >> 8));
    paragraph.text.visitChildren((span) {
      final style = span.style ?? paragraph.text.style;
      final words = span is TextSpan ? span.text?.trim() ?? '' : '';
      final color = style?.color ?? paragraph.text.style?.color;
      // Switched-off buttons are faint on purpose.
      if (words.isEmpty || color == null || color.a < .5) return true;
      final points = style?.fontSize ?? paragraph.text.style?.fontSize ?? 14;
      final ratio = _contrast(Color.alphaBlend(color, behind), behind);
      if (ratio < (points >= 24 ? 3 : 4.5) - .01) {
        weak.add(
          '[contrast] "$words" ${points.round()} px ${ratio.toStringAsFixed(2)} '
          '${color.toARGB32().toRadixString(16)} on ${behind.toARGB32().toRadixString(16)}',
        );
      }
      return true;
    });
  }
  return weak;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final accounts =
      jsonDecode(File(Platform.environment['BQ_ACCOUNTS']!).readAsStringSync())
          as Map<String, dynamic>;
  final config =
      jsonDecode(File('config/local.json').readAsStringSync())
          as Map<String, dynamic>;
  final order = accounts['order'],
      chat = accounts['chat'],
      manual = accounts['manual'],
      report = accounts['report'];
  final code = accounts['baker']['code'];

  setUpAll(() async {
    // Without the real fonts every letter is a square of the same width.
    for (final (family, file) in [
      ('Manrope', 'assets/fonts/Manrope.ttf'),
      ('Fraunces', 'assets/fonts/Fraunces.ttf'),
    ]) {
      final bytes = File(file).readAsBytesSync();
      await (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
  });

  Future<void> screens(
    WidgetTester tester,
    String? who,
    List<String> paths,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final semantics = tester.ensureSemantics();
    var product = '';
    final container = await tester.runAsync(() async {
      // ignore: invalid_use_of_visible_for_testing_member
      SharedPreferences.setMockInitialValues({});
      final client = SupabaseClient(
        config['SUPABASE_URL'],
        config['SUPABASE_PUBLISHABLE_KEY'],
        authOptions: const AuthClientOptions(
          authFlowType: AuthFlowType.implicit,
          autoRefreshToken: false,
        ),
      );
      addTearDown(client.dispose);
      if (who != null) {
        await client.auth.signInWithPassword(
          email: accounts[who]['email'],
          password: accounts[who]['password'],
        );
        final menu = await client.rpc('public_menu', params: {'p_code': code});
        product = (menu as List).first['id'];
      }
      final backend = BackendConfig(
        mode: 'live',
        url: config['SUPABASE_URL'],
        publishableKey: config['SUPABASE_PUBLISHABLE_KEY'],
        termsUrl: 'https://example.invalid/terms',
        privacyUrl: 'https://example.invalid/privacy',
      );
      final preferences = await SharedPreferences.getInstance();
      return ProviderContainer(
        overrides: [
          backendConfigProvider.overrideWithValue(backend),
          supabaseClientProvider.overrideWithValue(client),
          authRepositoryProvider.overrideWith(
            (ref) async => SupabaseAuthRepository(client, backend, preferences),
          ),
          incomingAuthLinksProvider.overrideWithValue(const Stream.empty()),
          initialAuthLinkProvider.overrideWithValue(Future.value(null)),
          liveUpdatesProvider.overrideWithValue(null),
        ],
      );
    });
    addTearDown(container!.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const BakeQuoteApp(),
      ),
    );

    Future<void> settle([int calm = 3]) async {
      for (var quiet = 0, i = 0; quiet < calm && i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 400));
        final busy = find
            .byWidgetPredicate((w) => w is ProgressIndicator)
            .evaluate()
            .isNotEmpty;
        quiet = busy ? 0 : quiet + 1;
      }
    }

    final problems = <String>[];
    var at = '';
    final report = FlutterError.onError;
    FlutterError.onError = (details) => problems.add(
      '$at: ${details.exceptionAsString().split('\n').first} '
      '${RegExp(r'[^ ]*lib/features[^ ]*').firstMatch('$details')?[0] ?? ''}',
    );
    try {
      await settle();
      for (var path in paths) {
        path = path.replaceFirst(':product', product);
        at = path;
        container.read(routerProvider).go(path);
        await settle();
        final shown = container
            .read(routerProvider)
            .routerDelegate
            .currentConfiguration
            .uri;
        if ('$shown' != path) problems.add('$path went to $shown');
        final scrollables = find.byType(Scrollable);
        var before = -1.0;
        final largest = <String, Size>{};
        for (var page = 0; page < 40; page++) {
          final unnamed = await labeledTapTargetGuideline.evaluate(tester);
          if (!unnamed.passed) {
            problems.add('$path [no label] ${unnamed.reason}');
          }
          for (final node
              in find.semantics.byAction(SemanticsAction.tap).evaluate()) {
            if (node.isInvisible ||
                node.flagsCollection.isHidden ||
                node.isMergedIntoParent) {
              continue;
            }
            // Half under the title bar it looks small; elsewhere it does not.
            final label = node.label.isEmpty ? '$node' : node.label;
            final old = largest[label] ?? Size.zero, now = node.rect.size;
            largest[label] = Size(
              math.max(old.width, now.width),
              math.max(old.height, now.height),
            );
          }
          problems.addAll([
            for (final text in await weakTexts(tester)) '$path $text',
          ]);
          final all = [
            for (final e in scrollables.evaluate())
              if (e is StatefulElement) e.state as ScrollableState,
          ];
          final main = all
              .where(
                (s) =>
                    s.position.axis == Axis.vertical &&
                    s.position.hasContentDimensions &&
                    s.position.maxScrollExtent > 0,
              )
              .firstOrNull;
          if (main == null || main.position.pixels == before) break;
          before = main.position.pixels;
          main.position.jumpTo(
            (before + 300).clamp(0, main.position.maxScrollExtent),
          );
          await settle(1);
        }
        problems.addAll([
          for (final MapEntry(key: label, value: size) in largest.entries)
            // Seven days have to fit next to each other on every phone.
            if (size.shortestSide < 47.9 &&
                !RegExp(r'^\w{3} \d+ \w{3} \d{4},').hasMatch(label))
              '$path [small button] $label $size',
        ]);
      }
      // Connections stay open for a moment after the last request.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 20));
    } finally {
      FlutterError.onError = report;
      semantics.dispose();
    }
    if (problems.isNotEmpty) fail(problems.toSet().join('\n'));
  }

  for (final scale in [1.0, 2.0]) {
    final size = '${(scale * 100).round()}% text';
    void check(String name, String? who, List<String> paths) =>
        testWidgets('$name screens, $size', (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          await screens(tester, who, paths);
        });
    check('Signed-out', null, [
      for (final view in ['login', 'register', 'forgot']) '/auth/$view',
    ]);
    check('Customer', 'customer', [
      '/live/customer/home?bakery=$code',
      '/live/customer/request/${accounts['baker']['business']}/:product',
      for (final view in ['orders', 'messages', 'account'])
        '/live/customer/$view',
      '/live/customer/notifications',
      '/live/customer/blocked',
      '/live/customer/delete-account',
      '/live/customer/requests/$order',
      '/live/customer/messages/$chat',
    ]);
    check('Baker', 'baker', [
      for (final view in ['today', 'calendar', 'orders', 'messages', 'account'])
        '/live/baker/$view',
      '/live/baker/setup',
      '/live/baker/contacts',
      '/live/baker/notifications',
      '/live/baker/blocked',
      '/live/baker/delete-account',
      '/live/baker/requests/$order',
      '/live/baker/requests/$manual',
      '/live/baker/messages/$chat',
    ]);
    check('Operator', 'operator', [
      '/live/customer/reports',
      '/live/customer/reports/$report',
    ]);
  }
}
