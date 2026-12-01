import 'package:mindfriend/platform/reminder_platform.dart';

/// Records OS calls; can be told to grant or refuse permission and to fail.
class FakeReminderPlatform implements ReminderPlatform {
  FakeReminderPlatform({this.grant = true});

  bool grant;
  bool failSchedule = false;
  final Map<int, int> scheduled = {};
  final List<int> cancelled = [];
  final List<String> bodies = [];

  @override
  Future<bool> requestPermission() async => grant;

  @override
  Future<void> schedule(
    int id,
    int utcMillis,
    String title,
    String body,
  ) async {
    if (failSchedule) throw StateError('os refused');
    scheduled[id] = utcMillis;
    bodies.add('$title|$body');
  }

  @override
  Future<void> cancel(int id) async {
    scheduled.remove(id);
    cancelled.add(id);
  }
}
