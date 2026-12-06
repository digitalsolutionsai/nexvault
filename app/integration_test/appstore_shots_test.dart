// App Store screenshot driver: run it through scripts/store-shots/run.sh on the Mac (see the
// README there), which starts the orchestrator that this test talks to on 127.0.0.1:8765.
// Wipes the app's data, onboards "An", builds fictional demo workspaces with two `nv` peers
// (Hà, Tuan) driven by the orchestrator, then walks the screens in English and Vietnamese and
// asks the orchestrator to take a simulator screenshot at each one. All names and values are fake.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nexvault/core/bridge.dart';
import 'package:nexvault/core/keys.dart';
import 'package:nexvault/l10n/l10n.dart';
import 'package:nexvault/main.dart' as app;

const pin = '135790';

Future<String> orch(String path, [String body = '']) async {
  final c = HttpClient();
  try {
    final rq = await c.postUrl(Uri.parse('http://127.0.0.1:8765/$path'));
    final b = utf8.encode(body);
    rq.contentLength = b.length;
    rq.add(b);
    final rs = await rq.close();
    final out = await rs.transform(utf8.decoder).join();
    if (rs.statusCode != 200) throw Exception('orch $path: $out');
    return out;
  } finally {
    c.close();
  }
}

Future<void> settle(WidgetTester t, [double seconds = 2]) async {
  for (var i = 0; i < seconds * 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> enterPin(WidgetTester t) async {
  for (final d in pin.split('')) {
    await t.tap(find.text(d).last);
    await t.pump(const Duration(milliseconds: 150));
  }
  await settle(t, 1);
}

Future<void> shot(WidgetTester t, String name) async {
  await settle(t, 1.5);
  await t.runAsync(() => orch('shot?name=$name'));
}

Future<dynamic> core(WidgetTester t, String cmd, [Map<String, dynamic> a = const {}]) async =>
    (await t.runAsync(() => Core.call(cmd, a)));

/// The app creates a workspace in a ceremony; the peer joins it through the orchestrator.
Future<String> ceremony(WidgetTester t, String name, String who) async {
  await t.runAsync(() => Keys.refreshNet());
  final inv = (await core(t, 'ceremony_create', {'name': name}))['invite'] as String;
  await t.runAsync(() => orch('join?who=$who', inv));
  Map st = {};
  for (var i = 0; i < 100; i++) {
    st = await core(t, 'ceremony_status');
    if ((st['joiners'] as List).isNotEmpty) break;
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 200)));
  }
  final j = (st['joiners'] as List).first as Map;
  await t.runAsync(() => orch('pick?who=$who', j['code'] as String));
  for (var i = 0; i < 100; i++) {
    st = await core(t, 'ceremony_status');
    if (((st['joiners'] as List).first as Map)['verified'] == true) break;
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 200)));
  }
  await core(t, 'ceremony_accept', {'pk': j['pk']});
  final ws = (await core(t, 'ceremony_finish'))['ws'] as String;
  await t.runAsync(() => orch('wait?who=$who&prefix=WS'));
  await t.runAsync(() => orch('stop?who=$who'));
  return ws;
}

/// The app hosts a group sync; the peer joins with the ticket (same direction as the ceremony).
Future<void> syncFrom(WidgetTester t, String who, String ws) async {
  await t.runAsync(() => Keys.refreshNet());
  final ticket = (await core(t, 'sync_host', {'ws': ws, 'minutes': 2}))['ticket'] as String;
  final r = await t.runAsync(() => orch('syncjoin?who=$who', ticket));
  await t.runAsync(() => orch('log', 'sync $who: $r'));
  await t.runAsync(() => Future.delayed(const Duration(seconds: 1)));
  await core(t, 'sync_stop');
  await t.runAsync(() => orch('stop?who=$who'));
}

/// A fake .p12 that starts like a real PKCS#12 file (the preview shows the base64 head).
String fakeP12() {
  final head = base64.decode('MIIKpAIBAzCCCm4GCSqGSIb3DQEHAaCCCl8EggpbMIIKVzCCBg8GCSqGSIb3DQEHBqCCBgAwggX8');
  final r = Random(7);
  return base64.encode([...head, ...List.generate(2600, (_) => r.nextInt(256))]);
}

Future<void> back(WidgetTester t) async {
  await app.navKey.currentState!.maybePop();
  await settle(t, 1.2);
}

Future<void> walk(WidgetTester t, String lang) async {
  // 01 home
  await shot(t, '${lang}_home');
  // 02 workspace
  await t.tap(find.text('Founders').first);
  await settle(t, 2);
  await shot(t, '${lang}_ws');
  // 04 secret, content hidden, history
  await t.tap(find.text('Push cert').first);
  await settle(t, 2);
  await shot(t, '${lang}_secret');
  // 03 revealed, counting down
  await t.tap(find.text(tr.secretShow10s));
  await settle(t, 1);
  await enterPin(t);
  await settle(t, 1.2);
  await shot(t, '${lang}_reveal');
  await settle(t, 9);
  await back(t);
  // 05 sync
  await t.tap(find.text(tr.workspaceOpenSync));
  await settle(t, 3);
  await shot(t, '${lang}_sync');
  await back(t);
  if (find.text(tr.workspaceOpenSync).evaluate().isEmpty && find.text(tr.syncEnd).evaluate().isNotEmpty) {
    await t.tap(find.text(tr.syncEnd).last);
    await settle(t, 1);
  }
  await back(t);
  // 06 lock
  await t.tap(find.byTooltip(tr.homeLockApp));
  await settle(t, 1.5);
  await shot(t, '${lang}_lock');
  await enterPin(t);
  await settle(t, 3);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('App Store screenshots', (t) async {
    Keys.noDeviceLockForTests = true;
    await t.runAsync(() => Keys.wipe());
    language.value = 'en';

    app.main(); // reads the iOS biometry type before runApp
    await settle(t, 3);
    await t.runAsync(() => orch('log', 'bioKind=$iosBioKind bioName=$bioName'));
    await t.tap(find.text(tr.introSkip));
    await settle(t, 1);
    await t.enterText(find.byType(TextField), 'An');
    await t.pump();
    await t.tap(find.text(tr.authContinue));
    await settle(t, 2);
    await t.tap(find.text(tr.authUseAppPin));
    await settle(t, 1);
    await enterPin(t);
    await enterPin(t);
    await settle(t, 4); // Argon2id
    if (find.text(tr.authLater).evaluate().isNotEmpty) {
      await t.tap(find.text(tr.authLater));
      await settle(t, 1);
    }
    expect(find.text(tr.homeTitle), findsOneWidget);

    // ---- demo data (fictional)
    final founders = await ceremony(t, 'Founders', 'ha');
    await t.runAsync(() => orch('call?who=ha', jsonEncode({
          'cmd': 'put_secret', 'ws': founders, 'name': 'Push cert', 'kind': 'p12',
          'fields': [['*Mật khẩu .p12', 'P12-s3cret-pass'], ['Hết hạn', '2027-05-01']],
          'file_name': 'push_cert.p12', 'content_b64': fakeP12(),
        })));
    await syncFrom(t, 'ha', founders);

    final ios = (await core(t, 'put_folder', {'ws': founders, 'name': 'iOS'}))['id'];
    await core(t, 'put_secret', {
      'ws': founders, 'name': 'APNs key', 'kind': 'p8', 'folder': ios,
      'fields': [['Key ID', 'ABC123DEFG'], ['Team ID', 'XYZ987TEAM']], 'file_name': 'AuthKey_ABC123DEFG.p8',
      'text': '-----BEGIN PRIVATE KEY-----\nMIGTAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBHkwdwIBAQQgExampleOnlyKey\n-----END PRIVATE KEY-----\n',
    });
    var id = (await core(t, 'put_secret', {'ws': founders, 'name': 'Stripe live', 'kind': 'text', 'text': 'sk_live_example_1'}))['id'];
    await core(t, 'put_secret', {'ws': founders, 'id': id, 'name': 'Stripe live', 'kind': 'text', 'text': 'sk_live_example_2'});
    await core(t, 'put_secret', {'ws': founders, 'id': id, 'name': 'Stripe live', 'kind': 'text', 'text': 'sk_live_example_3'});
    id = (await core(t, 'put_secret', {'ws': founders, 'name': 'Admin console', 'kind': 'text', 'text': 'admin / Example-Pass-1'}))['id'];
    await core(t, 'put_secret', {'ws': founders, 'id': id, 'name': 'Admin console', 'kind': 'text', 'text': 'admin / Example-Pass-2'});

    final ws = await core(t, 'workspace', {'ws': founders}) as Map;
    final push = (ws['secrets'] as List).firstWhere((s) => s['name'] == 'Push cert')['id'];
    for (final a in ['copied', 'copied', 'viewed']) {
      await core(t, 'reveal', {'ws': founders, 'id': push, 'action': a});
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 1100)));
    }

    final devops = await ceremony(t, 'DevOps', 'tuan');
    await t.runAsync(() => orch('call?who=tuan', jsonEncode({
          'cmd': 'put_secret', 'ws': devops, 'name': 'Production .env', 'kind': 'env', 'file_name': '.env.production',
          'text': 'DATABASE_URL=postgres://app:example@db.internal:5432/app\nREDIS_URL=redis://cache.internal:6379\n',
        })));
    await syncFrom(t, 'tuan', devops);

    // reload the home screen: lock and unlock
    await t.tap(find.byTooltip(tr.homeLockApp));
    await settle(t, 1.5);
    await enterPin(t);
    await settle(t, 4);

    await walk(t, 'en');
    language.value = 'vi';
    await settle(t, 2);
    await walk(t, 'vi');
    await t.runAsync(() => orch('quit'));
  }, timeout: const Timeout(Duration(minutes: 20)));
}
