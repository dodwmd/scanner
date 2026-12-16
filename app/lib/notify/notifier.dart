import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';

import '../capture/session.dart';
import '../cloud/client.dart';
import 'watcher.dart';

const _taskName = 'meshwalk.checkModels';
const _uniqueName = 'meshwalk-check-models';

final _plugin = FlutterLocalNotificationsPlugin();
bool _ready = false;

Future<void> _init() async {
  if (_ready) return;
  await _plugin.initialize(
    settings: const InitializationSettings(android: AndroidInitializationSettings('@drawable/ic_launcher_monochrome')),
  );
  _ready = true;
}

Future<PendingJobs> pendingJobs() async =>
    PendingJobs(File('${(await getApplicationDocumentsDirectory()).path}/pending_jobs.json'));

/// Asks Android for permission to show notifications (Android 13+ shows a system dialog).
Future<bool> requestNotificationPermission() async {
  await _init();
  final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  return await android?.requestNotificationsPermission() ?? false;
}

Future<void> showModelReady(ReadyModel m) async {
  await _init();
  await _plugin.show(
    id: m.jobId.hashCode & 0x7fffffff,
    title: 'Your 3D model is ready',
    body: m.scanName,
    notificationDetails: const NotificationDetails(
      android: AndroidNotificationDetails(
        'model_ready',
        'Model ready',
        channelDescription: 'Tells you when a 3D model has finished building',
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
      ),
    ),
  );
}

/// Starts a periodic background check (Android's minimum is 15 minutes) while jobs are pending.
Future<void> watchInBackground() async {
  await Workmanager().initialize(backgroundDispatcher);
  await Workmanager().registerPeriodicTask(
    _uniqueName,
    _taskName,
    frequency: const Duration(minutes: 15),
    constraints: Constraints(networkType: NetworkType.connected),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
  );
}

Future<void> stopWatching() => Workmanager().cancelByUniqueName(_uniqueName);

/// One check: used by the background task (and callable from the app).
Future<int> checkAndNotify() async {
  final base = await getApplicationDocumentsDirectory();
  final settings = await CloudSettings.load(File('${base.path}/settings.json'));
  final pending = PendingJobs(File('${base.path}/pending_jobs.json'));
  if (!settings.configured || (await pending.load()).isEmpty) return 0;
  final client = ScannerClient(settings);
  final sessions = await CaptureSession.listAll(Directory('${base.path}/sessions'));
  final ready = await collectReady(pending: pending, sessions: sessions, status: client.status);
  for (final m in ready) {
    await showModelReady(m);
  }
  return ready.length;
}

@pragma('vm:entry-point')
void backgroundDispatcher() {
  Workmanager().executeTask((task, input) async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      await checkAndNotify();
      final base = await getApplicationDocumentsDirectory();
      if ((await PendingJobs(File('${base.path}/pending_jobs.json')).load()).isEmpty) {
        await stopWatching();
      }
    } catch (_) {
      return false; // let WorkManager retry with backoff
    }
    return true;
  });
}
