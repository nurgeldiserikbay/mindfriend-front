import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/app/app.dart';
import 'package:mindfriend/app/settings_controller.dart';

/// Pumps the app at a phone-sized viewport (360dp, doc 30) with given text scale.
Future<SettingsController> pumpApp(
  WidgetTester tester, {
  Locale locale = const Locale('ru'),
  double textScale = 1.0,
  Size size = const Size(360, 740),
  Widget? home,
}) async {
  tester.view.physicalSize = size * tester.view.devicePixelRatio;
  addTearDown(tester.view.resetPhysicalSize);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final settings = SettingsController(locale: locale);
  await tester.pumpWidget(MindFriendApp(settings: settings, home: home));
  await tester.pumpAndSettle();
  return settings;
}
