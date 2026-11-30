import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:camera/camera.dart' show CameraException, availableCameras;
import 'package:flutter_zxing/flutter_zxing.dart';
import 'package:path_provider/path_provider.dart';

import '../core/bridge.dart';
import '../core/keys.dart';
import '../l10n/l10n.dart';
import '../ui/theme.dart';
import '../ui/hotspot.dart';
import '../ui/widgets.dart';
import 'ceremony.dart';
import 'sync.dart';

/// Bumped when a link opened from outside the app has been handled, so the home list (which
/// did not open that screen itself) reloads.
final linkHandled = ValueNotifier<int>(0);

/// Open a link handed over by Android: a nexvault:// code, or a QR image shared from
/// another app (`nexvault-image:<path>`, written by ShareReceiverActivity).
Future<void> openLink(BuildContext context, String link) async {
  try {
    await _openLink(context, link);
  } finally {
    linkHandled.value++;
  }
}

Future<void> _openLink(BuildContext context, String link) async {
  const img = 'nexvault-image:';
  if (!link.startsWith(img)) {
    if (link.startsWith('nexvault://')) await openCode(context, link);
    return;
  }
  final f = File(link.substring(img.length));
  // defence in depth: only the share receiver's own cache folder (Kotlin checks this too)
  if (!f.path.contains('/cache/shared/qr-')) return;
  String? code;
  try {
    code = await qrInImage(f.path);
  } finally {
    await f.delete().catchError((_) => f);
  }
  if (!context.mounted) return;
  if (code == null) {
    toast(context, tr.scanNoCodeInImage, error: true);
    return;
  }
  await openCode(context, code);
}

/// The first nexvault:// QR code in an image file, read on the device by zxing-cpp.
Future<String?> qrInImage(String path) async {
  try {
    // a screenshot of a dense code (an invite with Wi-Fi details) needs more than the default 768 px
    final r = await zx.readBarcodesImagePathString(path, DecodeParams(format: Format.qrCode, tryHarder: true, maxSize: 2048));
    return r.codes.where((c) => c.isValid).map((c) => c.text).whereType<String>().where((t) => t.startsWith('nexvault://')).firstOrNull;
  } catch (_) {
    return null;
  }
}

/// Route any nexvault:// code to the right screen.
Future<void> openCode(BuildContext context, String code, {bool replace = false}) async {
  final (plain, wifi) = splitWifi(code.trim());
  code = plain;
  var joined = false;
  try {
    final kind = (await Core.call('code_kind', {'code': code}))['kind'];
    if (!context.mounted) return;
    final Widget? page = switch (kind) {
      'sync' => SyncJoinScreen(ticket: code),
      'invite' => CeremonyJoinScreen(invite: code),
      _ => null,
    };
    if (page == null) {
      toast(context, tr.scanNotNexVault, error: true);
      return;
    }
    // The host started a private Wi-Fi because there is no shared one: join it first, and leave
    // it again when the pairing or sync screen closes.
    if (wifi != null) {
      toast(context, tr.hotspotJoining('${wifi['s']}'));
      try {
        await Keys.wifiJoin(wifi);
        joined = true;
        if (Platform.isIOS) await Future<void>.delayed(const Duration(seconds: 3)); // DHCP
      } on PlatformException catch (e) {
        // this device cannot join Wi-Fi from an app (a Mac, an old Android): carry on over the
        // network it is on, the code also holds the host's other addresses
        if (e.code == 'unsupported') {
          if (context.mounted) ScaffoldMessenger.of(context).hideCurrentSnackBar(); // "joining…"
        } else if (e.code == 'vpn') {
          // the phone just left its usual Wi-Fi for nothing: going on would fail anyway
          if (context.mounted) {
            await showDialog<void>(
              context: context,
              builder: (d) => AlertDialog(
                title: Text(tr.hotspotVpnTitle),
                content: Text(tr.hotspotJoinVpn),
                actions: [TextButton(onPressed: () => Navigator.pop(d), child: Text(tr.authGotIt))],
              ),
            );
          }
          return;
        } else if (context.mounted) {
          toast(context, tr.hotspotJoinFailed, error: true);
        }
      } catch (_) {
        if (context.mounted) toast(context, tr.hotspotJoinFailed, error: true);
      }
      if (!context.mounted) return;
    }
    final route = MaterialPageRoute(builder: (_) => page);
    if (!replace) {
      await Navigator.push(context, route);
      return;
    }
    // Keep the scanner underneath until the join/sync screen closes, so whoever opened the
    // scanner (home) only reloads after the new data has arrived. pushReplacement would
    // complete the scanner's route immediately and the caller would reload too early.
    // The join screen may replace itself with the workspace when it finishes, so remove the
    // scanner's own route rather than popping whatever is on top.
    final nav = Navigator.of(context);
    final scanner = ModalRoute.of(context);
    await nav.push(route);
    if (nav.mounted && scanner != null && scanner.isActive) nav.removeRoute(scanner);
  } catch (e) {
    if (context.mounted) toast(context, errText(e), error: true);
  } finally {
    if (joined) await Keys.wifiLeave();
  }
}

class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key});
  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> with WidgetsBindingObserver {
  bool done = false;
  bool waitingSettings = false;

  /// null while the camera works; otherwise why it does not
  _CamError? camError;

  /// bumped to open the camera again (a new reader asks for the permission again)
  int attempt = 0;

  /// the system was already asked again once from here; a second refusal means "don't ask again"
  bool askedAgain = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // a Mac mini has no camera: the reader would stay black without saying so
    availableCameras()
        .then((c) {
          if (c.isEmpty && mounted) setState(() => camError = _CamError.failed);
        })
        .catchError((_) {});
  }

  /// Back from the system Settings screen: try the camera again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed && waitingSettings) {
      waitingSettings = false;
      _retry();
    }
  }

  void _retry() => setState(() {
    camError = null;
    attempt++;
  });

  void _cameraReady(Object? controller, Exception? e) {
    if (e == null || !mounted) return;
    final denied = e is CameraException && e.code.startsWith('CameraAccess');
    setState(() => camError = denied ? _CamError.denied : _CamError.failed);
  }

  Future<void> _found(String? v) async {
    if (done || v == null || !v.startsWith('nexvault://')) return;
    // drops the reader, which closes the camera while the next screen is open
    setState(() => done = true);
    await openCode(context, v, replace: true);
    // still the top screen: the code was refused (expired, not NexVault), so scan again.
    // After a successful join this route is being removed: do not open the camera again.
    if (mounted && ModalRoute.of(context)?.isCurrent == true) setState(() => done = false);
  }

  Future<void> _fromImage() async {
    final r = await Keys.away(() => FilePicker.pickFiles(type: FileType.image));
    if (r.isEmpty) return;
    // picked images may be content:// URIs; copy to a temp file for the scanner
    final tmp = File('${(await getTemporaryDirectory()).path}/nv-scan-${DateTime.now().millisecondsSinceEpoch}');
    await tmp.writeAsBytes(await r.first.readAsBytes());
    final v = await qrInImage(tmp.path);
    await tmp.delete().catchError((_) => tmp);
    if (v == null) {
      if (mounted) toast(context, tr.scanNoCodeInImage, error: true);
      return;
    }
    _found(v);
  }

  Future<void> _paste() async {
    final clip = (await Clipboard.getData('text/plain'))?.text ?? '';
    if (!mounted) return;
    final c = TextEditingController(text: clip.startsWith('nexvault://') ? clip : '');
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr.scanPaste),
        content: TextField(
          controller: c,
          maxLines: 4,
          minLines: 2,
          decoration: const InputDecoration(hintText: 'nexvault://…'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr.scanCancel)),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text), child: Text(tr.scanOpenCode)),
        ],
      ),
    );
    if (v != null && v.trim().isNotEmpty) _found(v.trim());
  }

  Widget _camera() {
    if (done) return const SizedBox.expand();
    final err = camError;
    if (err == null) {
      return ReaderWidget(
        key: ValueKey(attempt),
        codeFormat: Format.qrCode,
        onScan: (c) => _found(c.isValid ? c.text : null),
        onControllerCreated: _cameraReady,
        cropPercent: 0.8,
        tryHarder: true,
        showGallery: false,
        showToggleCamera: false,
        showFlashlight: false,
        allowPinchZoom: false,
        scanDelay: const Duration(milliseconds: 200),
        scanDelaySuccess: Duration.zero,
      );
    }
    final denied = err == _CamError.denied;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.no_photography_outlined, color: NV.dSub, size: 40),
            const SizedBox(height: 12),
            Text(
              denied ? tr.scanCameraDenied : tr.scanCameraFailed,
              textAlign: TextAlign.center,
              style: const TextStyle(color: NV.dSub),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () async {
                // Android asks a second time; after that, and always on iOS, the switch is in Settings
                if (denied && (askedAgain || Platform.isIOS)) {
                  setState(() => waitingSettings = true);
                  await Keys.openAppSettings();
                } else {
                  askedAgain = askedAgain || denied;
                  _retry();
                }
              },
              icon: const Icon(Icons.photo_camera_outlined),
              label: Text(tr.scanAllowCamera),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DarkZone(
    child: Scaffold(
      appBar: AppBar(title: Text(tr.scanTitle)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Text(tr.scanHint, style: NV.dark().textTheme.bodySmall), // context is above DarkZone
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: ColoredBox(color: Colors.black, child: _camera()),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _fromImage,
                      icon: const Icon(Icons.image_outlined),
                      label: Text(tr.scanPickImage),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(onPressed: _paste, icon: const Icon(Icons.content_paste), label: Text(tr.scanPaste)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

enum _CamError { denied, failed }
