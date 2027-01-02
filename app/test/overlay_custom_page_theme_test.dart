import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk_satellite/app_container.dart';
import 'package:kiosk_satellite/managers/browser/browser_manager.dart';
import 'package:kiosk_satellite/managers/browser/color_scheme_script.dart';
import 'package:kiosk_satellite/managers/js_api/js_api_manager.dart';
import 'package:kiosk_satellite/managers/settings/definitions.dart' as defs;
import 'package:kiosk_satellite/ui/kiosk_screen.dart';
import 'package:kiosk_satellite/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// WebViews as empty boxes that hand over a recording controller.
class _FakeWebViews extends InAppWebViewPlatform {
  final views = <_FakeWebView>[];

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) {
    final view = _FakeWebView(params);
    views.add(view);
    return view;
  }
}

class _FakeWebView extends PlatformInAppWebViewWidget {
  _FakeWebView(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand();

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      controller as T;

  @override
  void dispose() {}
}

class _FakeController extends Fake implements InAppWebViewController {
  final removed = <String>[];
  final added = <UserScript>[];
  final ran = <String>[];

  @override
  Future<void> removeUserScriptsByGroupName({required String groupName}) async {
    removed.add(groupName);
  }

  @override
  Future<void> addUserScript({required UserScript userScript}) async {
    added.add(userScript);
  }

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    ran.add(source);
  }

  @override
  void addJavaScriptHandler({
    required String handlerName,
    required Function callback,
  }) {}
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const backgroundChannel = MethodChannel('kiosk_satellite/background');
  const lockChannel = MethodChannel('kiosk_satellite/kiosk_lock');

  Future<(AppContainer, _FakeWebViews)> open(
    WidgetTester tester,
    String url, {
    String maUrl = '',
  }) async {
    final webViews = _FakeWebViews();
    InAppWebViewPlatform.instance = webViews;
    SharedPreferences.setMockInitialValues({});
    final c = AppContainer();
    await c.settings.init();
    await c.settings.set(defs.sendspinMaUrl, maUrl);
    c.device.appVersion = 'test';
    c.jsApi = JsApiManager(c.bus, c.commands, c.log, c.device.appVersion);
    // Held back, so the dashboard's own WebView never mounts.
    final activityAttached = Completer<bool>();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      backgroundChannel,
      (call) async =>
          call.method == 'isActivityAttached' ? activityAttached.future : null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      lockChannel,
      (call) async => null,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      activityAttached.complete(true);
      await tester.pump();
      for (final channel in [backgroundChannel, lockChannel]) {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      }
      await c.settings.dispose();
      await c.bus.dispose();
      await c.log.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        navigatorObservers: [kioskRouteObserver],
        home: KioskScreen(container: c),
      ),
    );
    c.browser.showLinkOverlay(url);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    return (c, webViews);
  }

  Iterable<UserScript> schemeScripts(_FakeWebView view) =>
      (view.params.initialUserScripts ?? const <UserScript>[]).where(
        (s) => s.groupName == BrowserManager.customPageSchemeGroup,
      );

  testWidgets('a custom page in the overlay follows the kiosk theme '
      '(issue #2294)', (tester) async {
    final (c, webViews) = await open(
      tester,
      'https://ha.test/local/page/index.html',
    );
    final view = webViews.views.last;
    expect(
      schemeScripts(view).single.source,
      customPageColorSchemeJs(dark: c.pageState.pageDark.value),
    );

    final controller = _FakeController();
    view.params.onWebViewCreated!(controller);
    final dark = !c.pageState.pageDark.value;
    c.pageState.pageDark.value = dark;
    await tester.pump();
    expect(controller.removed, [BrowserManager.customPageSchemeGroup]);
    expect(controller.added.single.source, customPageColorSchemeJs(dark: dark));
    expect(controller.ran, [colorSchemeSetJs(dark: dark)]);

    // The closed page no longer listens.
    await tester.pumpWidget(const SizedBox.shrink());
    c.pageState.pageDark.value = !dark;
    await tester.pump();
    expect(controller.added, hasLength(1));
  });

  testWidgets('the Music Assistant page keeps its own theme script', (
    tester,
  ) async {
    final (_, webViews) = await open(
      tester,
      'http://ma.test:8095/',
      maUrl: 'http://ma.test:8095',
    );
    expect(schemeScripts(webViews.views.last), isEmpty);
  });
}
