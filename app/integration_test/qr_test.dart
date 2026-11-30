// On-device check of the QR reader (zxing-cpp through flutter_zxing's native library):
//   flutter test integration_test/qr_test.dart -d <device>
// Draws codes with qr_flutter, saves them as PNG files and reads them back the way
// "From image" and shared pictures do. Needs no camera, so it runs on simulators too.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nexvault/screens/scan.dart';
import 'package:nexvault/ui/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

Future<String> png(String name, Future<ui.Image> Function() draw) async {
  final img = await draw();
  final bytes = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
  final f = File('${(await getTemporaryDirectory()).path}/$name.png');
  await f.writeAsBytes(bytes);
  return f.path;
}

/// White margin around the code, as in a screenshot (QrPainter draws none).
Future<String> framed(String name, String data, double code, double side) => png(name, () async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawRect(Rect.fromLTWH(0, 0, side, side), Paint()..color = Colors.white);
  final q = await QrPainter(data: data, version: QrVersions.auto).toImage(code);
  c.drawImage(q, Offset((side - code) / 2, (side - code) / 2), Paint());
  return rec.endRecording().toImage(side.toInt(), side.toInt());
});

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // Fictional codes of realistic length; the reader only checks the nexvault:// prefix.
  const short = 'nexvault://sync/AbCdEf0123456789';
  final dense = 'nexvault://invite/${'Zq8xR2mN5pL7vT1wY4kH9cB3dF6gJ0sA' * 16}#wifi=S:NexVault-Test;P:example-pass;';

  testWidgets('reads a short code', (t) async {
    final p = await t.runAsync(() => framed('short', short, 600, 800));
    expect(await t.runAsync(() => qrInImage(p!)), short);
  });

  testWidgets('reads a dense invite from a large screenshot', (t) async {
    final p = await t.runAsync(() => framed('dense', dense, 1100, 1600));
    expect(await t.runAsync(() => qrInImage(p!)), dense);
  });

  testWidgets('ignores codes that are not NexVault', (t) async {
    final p = await t.runAsync(() => framed('other', 'https://example.com', 600, 800));
    expect(await t.runAsync(() => qrInImage(p!)), isNull);
  });

  testWidgets('an image without a code gives null', (t) async {
    final p = await t.runAsync(
      () => png('blank', () {
        final rec = ui.PictureRecorder();
        Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 400, 400), Paint()..color = Colors.white);
        return rec.endRecording().toImage(400, 400);
      }),
    );
    expect(await t.runAsync(() => qrInImage(p!)), isNull);
  });

  testWidgets('reads the picture that "Send code" shares', (t) async {
    final p = await t.runAsync(() async {
      final f = File('${(await getTemporaryDirectory()).path}/shared.png');
      await f.writeAsBytes(await qrPng(dense));
      return f.path;
    });
    expect(await t.runAsync(() => qrInImage(p!)), dense);
  });
}
