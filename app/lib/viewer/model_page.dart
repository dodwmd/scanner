import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:model_viewer_plus/model_viewer_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../capture/guidance.dart';
import '../cloud/report.dart';
import '../theme.dart';
import 'measure.dart';
import 'measure_js.dart';

/// Orbit/zoom viewer for a reconstructed GLB. Uses model-viewer (bundled JS, served
/// from a local HTTP server inside the app), so it works offline once downloaded.
/// Also measures distances between two tapped points and shares a picture of the current view.
class ModelPage extends StatefulWidget {
  const ModelPage({
    super.key,
    required this.file,
    required this.title,
    this.coverage,
    this.advice,
    this.note,
    this.report,
    this.loadFull,
    this.loadObj,
    this.trueScale = false,
  });

  /// Fetches the OBJ + textures zip (for Blender, MeshLab and similar), when the server has one.
  final Future<File> Function()? loadObj;

  /// Which photos made it into the model (shown when something is worth knowing).
  final ScanReport? report;

  /// Fetches the full-quality model for sharing, when [file] is the lighter viewing copy.
  final Future<File> Function()? loadFull;

  final File file;
  final String title;

  /// Set for a coverage check: {good_pct, weak_pct, gap_pct}. Shows a legend.
  final Map<String, dynamic>? coverage;

  /// What to do next, shown under the numbers of a coverage check.
  final CoverageAdvice? advice;

  /// Optional line shown over the model (used to say the sample is not a real scan).
  final String? note;

  /// The model's units are already metres (the bundled sample); real scans are not, so they start unscaled.
  final bool trueScale;

  @override
  State<ModelPage> createState() => _ModelPageState();
}

class _ModelPageState extends State<ModelPage> {
  WebViewController? _web;
  bool _measuring = false;
  int _points = 0; // 0, 1 or 2 points picked
  bool _missed = false;
  double? _raw; // last measured distance in model units
  MeasureScale _scale = const MeasureScale();
  Completer<String>? _shot;

  @override
  void initState() {
    super.initState();
    if (widget.trueScale) {
      _scale = const MeasureScale(factor: 1);
    } else {
      MeasureScale.load(widget.file).then((s) {
        if (mounted) setState(() => _scale = s);
      });
    }
  }

  void _js(String code) {
    unawaited(_web?.runJavaScript(code).catchError((Object _) {}));
  }

  void _onMeasure(String message) {
    final m = jsonDecode(message) as Map<String, dynamic>;
    setState(() {
      _missed = m['miss'] == true;
      if (_missed) return;
      _points = (m['n'] as num).toInt();
      _raw = _points == 2 ? (m['d'] as num).toDouble() : null;
    });
    if (_points == 2) HapticFeedback.selectionClick();
  }

  void _toggleMeasure() {
    setState(() {
      _measuring = !_measuring;
      _points = 0;
      _raw = null;
      _missed = false;
    });
    _js('window.mwMeasure && window.mwMeasure($_measuring)');
  }

  void _clear() {
    setState(() {
      _points = 0;
      _raw = null;
      _missed = false;
    });
    _js('window.mwClear && window.mwClear()');
  }

  Future<void> _setScale() async {
    final raw = _raw;
    if (raw == null) return;
    final next = await showDialog<MeasureScale>(
      context: context,
      builder: (_) => ScaleDialog(raw: raw, scale: _scale),
    );
    if (next == null || !mounted) return;
    setState(() => _scale = next);
    unawaited(next.save(widget.file));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
          actions: [
            if (widget.report != null)
              IconButton(
                tooltip: 'Scan report',
                icon: const Icon(Icons.fact_check_outlined),
                onPressed: () => _showReport(context, widget.report!),
              ),
            IconButton(
              tooltip: _measuring ? 'Stop measuring' : 'Measure distances',
              isSelected: _measuring,
              icon: const Icon(Icons.straighten),
              selectedIcon: const Icon(Icons.straighten, color: Palette.accent),
              onPressed: _toggleMeasure,
            ),
            PopupMenuButton<String>(
              tooltip: 'Share',
              icon: const Icon(Icons.ios_share),
              onSelected: (v) => switch (v) {
                'picture' => _sharePicture(context),
                'obj' => _shareObj(context),
                _ => _share(context),
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'picture', child: Text('Share a picture of this view')),
                const PopupMenuItem(value: 'glb', child: Text('Share 3D model (GLB)')),
                if (widget.loadObj != null) const PopupMenuItem(value: 'obj', child: Text('Share for desktop apps (OBJ zip)')),
              ],
            ),
          ],
        ),
        body: Stack(
          children: [
            ModelViewer(
              src: Uri.file(widget.file.path).toString(),
              alt: widget.title,
              cameraControls: true,
              cameraOrbit: '-30deg 68deg 85%',
              autoRotate: false,
              backgroundColor: Palette.bg,
              interactionPrompt: InteractionPrompt.none,
              debugLogging: false,
              relatedJs: measureScript,
              onWebViewCreated: (c) => _web = c,
              javascriptChannels: {
                JavascriptChannel('Measure', onMessageReceived: (m) => _onMeasure(m.message)),
                JavascriptChannel('Shot', onMessageReceived: (m) {
                  final c = _shot;
                  if (c != null && !c.isCompleted) c.complete(m.message);
                }),
              },
            ),
            if (_measuring)
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: MeasurePanel(
                  points: _points,
                  missed: _missed,
                  text: _raw == null ? null : _scale.format(_raw!),
                  calibrated: _scale.calibrated,
                  onSetScale: _raw == null ? null : _setScale,
                  onClear: _points == 0 ? null : _clear,
                ),
              )
            else ...[
              if (widget.coverage != null)
                Positioned(left: 12, right: 12, bottom: 12, child: _Legend(widget.coverage!, widget.advice)),
              if (widget.report != null && !widget.report!.isGood && widget.coverage == null && widget.note == null)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 12,
                  child: _ReportBanner(widget.report!, onTap: () => _showReport(context, widget.report!)),
                ),
              if (widget.note != null)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 12,
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xE6101316),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Palette.hairline),
                    ),
                    child: Text(widget.note!, style: const TextStyle(color: Palette.muted, fontSize: 13.5, height: 1.4)),
                  ),
                ),
            ],
          ],
        ),
      );

  Future<void> _sharePicture(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    void fail() => messenger.showSnackBar(const SnackBar(content: Text('Could not take a picture of the view. Try again.')));
    if (_web == null) return fail();
    final done = _shot = Completer<String>();
    _js("window.mwShot && window.mwShot('#0E1012')");
    try {
      final data = await done.future.timeout(const Duration(seconds: 15));
      if (data.startsWith('ERR:') || data.isEmpty) return fail();
      final dir = await getTemporaryDirectory();
      final name = widget.title.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '').trim();
      final f = File('${dir.path}/${name.isEmpty ? 'Meshwalk view' : name}.jpg');
      await f.writeAsBytes(base64Decode(data), flush: true);
      await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'image/jpeg')], text: widget.title));
    } on TimeoutException {
      fail();
    } catch (_) {
      fail();
    } finally {
      _shot = null;
    }
  }

  Future<void> _share(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    var f = widget.file;
    if (widget.loadFull != null) {
      messenger.showSnackBar(const SnackBar(content: Text('Preparing the full-quality model…')));
      try {
        f = await widget.loadFull!();
      } catch (_) {
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(const SnackBar(content: Text('Could not get the full model. Check your connection.')));
        return;
      }
      messenger.hideCurrentSnackBar();
    }
    await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'model/gltf-binary')], text: widget.title));
  }

  Future<void> _shareObj(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(content: Text('Preparing the OBJ package…')));
    try {
      final f = await widget.loadObj!();
      messenger.hideCurrentSnackBar();
      await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'application/zip')], text: widget.title));
    } catch (_) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(const SnackBar(content: Text('Could not get the OBJ package. Check your connection.')));
    }
  }

  static void _showReport(BuildContext context, ScanReport r) => showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(r.headline),
          content: Text(r.advice.isEmpty ? 'Every photo went into the model.' : r.advice),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
}

/// Bottom card while measuring: what to tap next, the result, and how much to trust it.
@visibleForTesting
class MeasurePanel extends StatelessWidget {
  const MeasurePanel({
    required this.points,
    required this.missed,
    required this.text,
    required this.calibrated,
    required this.onSetScale,
    required this.onClear,
  });

  final int points;
  final bool missed;
  final String? text; // formatted distance once two points are picked
  final bool calibrated;
  final VoidCallback? onSetScale;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final prompt = missed
        ? 'That tap did not land on the model. Tap a surface.'
        : points == 0
            ? 'Tap the first point on the model.'
            : 'Tap the second point.';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xE6101316),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Palette.hairline),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Semantics(
          liveRegion: true,
          child: text == null
              ? Text(prompt, style: TextStyle(color: missed ? Palette.warn : Palette.text, fontSize: 15))
              : Text(text!,
                  style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
        ),
        if (text != null && !calibrated) ...[
          const SizedBox(height: 4),
          const Text(
            'Photo models have no real size yet. Measure something you know the length of, then tap Set scale.',
            style: TextStyle(color: Palette.warn, fontSize: 12.5, height: 1.35),
          ),
        ],
        const SizedBox(height: 4),
        const Text(
          'An estimate, not a survey: a few percent off is normal, more where few photos cover the area.',
          style: TextStyle(color: Palette.muted, fontSize: 12, height: 1.35),
        ),
        const SizedBox(height: 6),
        Row(children: [
          TextButton.icon(
            onPressed: onSetScale,
            icon: const Icon(Icons.square_foot, size: 18),
            label: Text(calibrated ? 'Change scale' : 'Set scale'),
          ),
          const Spacer(),
          TextButton(onPressed: onClear, child: const Text('New measurement')),
        ]),
      ]),
    );
  }
}

/// "How long is this really?" The entered length becomes the scale for the whole model.
@visibleForTesting
class ScaleDialog extends StatefulWidget {
  const ScaleDialog({required this.raw, required this.scale});
  final double raw;
  final MeasureScale scale;

  @override
  State<ScaleDialog> createState() => ScaleDialogState();
}

class ScaleDialogState extends State<ScaleDialog> {
  final _ctl = TextEditingController();
  late Units _units = widget.scale.units;
  String? _error;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _apply() {
    final m = parseLength(_ctl.text, _units);
    if (m == null) {
      setState(() => _error = 'Enter a length such as 2.4 m, 240 cm or 8 ft 2 in.');
      return;
    }
    Navigator.pop(context, widget.scale.withUnits(_units).calibrate(widget.raw, m));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Set the scale'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text(
              'Type how long the thing you just measured really is. Every other measurement in this model will '
              'use it. A long, straight length (a wall, a door frame) gives the best result.',
              style: TextStyle(color: Palette.muted, height: 1.4),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _ctl,
              autofocus: true,
              keyboardType: TextInputType.text,
              decoration: InputDecoration(
                labelText: 'Real length',
                hintText: _units == Units.metric ? 'e.g. 2.4 m' : 'e.g. 8 ft 2 in',
                errorText: _error,
                errorMaxLines: 3,
              ),
              onSubmitted: (_) => _apply(),
            ),
            const SizedBox(height: 12),
            SegmentedButton<Units>(
              segments: const [
                ButtonSegment(value: Units.metric, label: Text('Metric')),
                ButtonSegment(value: Units.imperial, label: Text('Feet')),
              ],
              selected: {_units},
              onSelectionChanged: (v) => setState(() => _units = v.first),
            ),
          ]),
        ),
        actions: [
          if (widget.scale.calibrated)
            TextButton(onPressed: () => Navigator.pop(context, widget.scale.reset()), child: const Text('Reset')),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: _apply, child: const Text('Set scale')),
        ],
      );
}

class _ReportBanner extends StatelessWidget {
  const _ReportBanner(this.r, {required this.onTap});
  final ScanReport r;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: '${r.headline}. Tap for details.',
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xE6101316),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Palette.hairline),
            ),
            child: Row(children: [
              Icon(Icons.info_outline, color: r.isPoor ? Palette.gap : Palette.warn),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(r.headline, style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text(
                    r.advice,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Palette.muted, fontSize: 12.5, height: 1.35),
                  ),
                ]),
              ),
            ]),
          ),
        ),
      );
}

class _Legend extends StatelessWidget {
  const _Legend(this.c, this.advice);
  final Map<String, dynamic> c;
  final CoverageAdvice? advice;

  @override
  Widget build(BuildContext context) {
    String pct(String k) => '${(c[k] as num?)?.round() ?? '?'}%';
    Widget stat(Color color, String label, String v) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text(label, style: const TextStyle(color: Palette.muted, fontSize: 12)),
            ]),
            const SizedBox(height: 2),
            Text(v, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
          ]),
        );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xE6101316),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Palette.hairline),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          stat(Palette.accent, 'Covered', pct('good_pct')),
          stat(Palette.warn, 'Weak', pct('weak_pct')),
          stat(Palette.gap, 'Gaps', pct('gap_pct')),
        ]),
        const SizedBox(height: 10),
        if (advice != null) ...[
          Text(advice!.headline,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: advice!.done ? Palette.accent : Palette.text,
              )),
          const SizedBox(height: 2),
        ],
        Text(
          advice?.detail ??
              'Pink marks holes and surfaces with too few angles. Take photos of them from different spots, then check again.',
          style: const TextStyle(color: Palette.muted, fontSize: 12.5, height: 1.35),
        ),
      ]),
    );
  }
}
