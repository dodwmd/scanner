import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// Remembers that the capture tips were shown (an empty marker file next to the scans).
class CaptureTipsStore {
  CaptureTipsStore(this.dir);
  final Directory dir;
  File get _marker => File('${dir.path}/capture_tips_seen');
  Future<bool> get seen => _marker.exists();
  Future<void> markSeen() async {
    await dir.create(recursive: true);
    await _marker.writeAsString('1');
  }
}

const captureTips = <(IconData, String, String)>[
  (Icons.directions_walk, 'Move, do not just turn', 'Depth comes from changing position. Turn a full circle, step sideways, then turn again.'),
  (Icons.layers_outlined, 'Overlap every shot', 'Each photo should share about two thirds of its view with the one before. Slow turns and short steps.'),
  (Icons.texture, 'Give it something to see', 'Plain white walls, mirrors and windows are hard. Keep furniture, doors or edges in the frame.'),
  (Icons.wb_sunny_outlined, 'Keep the light steady', 'Turn lights on, avoid shooting into windows, and use the lock button so exposure does not jump.'),
  (Icons.pan_tool_outlined, 'Hold still', 'Auto fires when the phone is steady. Blurry photos are thrown out later.'),
];

Future<void> showCaptureTips(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Palette.raised,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Semantics(
              header: true,
              child: const Text('Getting a good scan', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(height: 14),
            for (final (icon, title, body) in captureTips)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(icon, color: Palette.accent),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                      const SizedBox(height: 2),
                      Text(body, style: const TextStyle(color: Palette.muted, height: 1.4)),
                    ]),
                  ),
                ]),
              ),
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => Navigator.pop(c),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
                child: const Text('Got it'),
              ),
            ),
          ]),
        ),
      ),
    );
