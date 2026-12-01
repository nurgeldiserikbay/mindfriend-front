import 'dart:io';

import 'package:mindfriend/core/catalog/catalog.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

bool _tzReady = false;

tz.Location location(String name) {
  if (!_tzReady) {
    tzdata.initializeTimeZones();
    _tzReady = true;
  }
  return tz.getLocation(name);
}

ContentPackage loadCatalog() => ContentPackage.parse(
  File('assets/content/catalog-0.1.0.ru.json').readAsStringSync(),
);

String loadCatalogText() =>
    File('assets/content/catalog-0.1.0.ru.json').readAsStringSync();
