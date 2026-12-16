import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Remembers that the intro has been seen: an empty marker file next to the scans.
class OnboardingStore {
  OnboardingStore(this.dir);
  final Directory dir;

  File get _marker => File('${dir.path}/onboarding_done');

  Future<bool> get seen => _marker.exists();

  Future<void> markSeen() async {
    await dir.create(recursive: true);
    await _marker.writeAsString('1');
  }
}

class _Step {
  const _Step(this.icon, this.title, this.body);
  final IconData icon;
  final String title;
  final String body;
}

const onboardingSteps = <_Step>[
  _Step(
    Icons.view_in_ar,
    'Turn a room into a 3D model',
    'Take photos while you walk around a space or an object. Meshwalk builds a textured 3D model you can '
        'spin, zoom and share.',
  ),
  _Step(
    Icons.auto_mode,
    'Let Auto take the photos',
    'Tap Auto, then turn slowly or walk around. Meshwalk shoots when the phone is steady. '
        'The ring shows the directions you have covered; the grid button checks for gaps before you leave.',
  ),
  _Step(
    Icons.lock_outline,
    'Your photos stay yours',
    'Scans are stored on this phone. Photos are only sent when you tap upload, to the server you choose. '
        'Meshwalk needs the camera, and optionally notifications so it can tell you when a model is ready. '
        'No location, no contacts, no account.',
  ),
];

/// Three short pages shown on first launch (and from About). Calls [onDone] on
/// "Get started" or "Skip"; the caller decides what happens next.
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key, required this.onDone});
  final VoidCallback onDone;

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  final _controller = PageController();
  int _page = 0;

  bool get _last => _page == onboardingSteps.length - 1;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _next() {
    if (_last) {
      widget.onDone();
    } else {
      _controller.nextPage(duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Column(children: [
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: TextButton(
                  onPressed: widget.onDone,
                  child: const Text('Skip'),
                ),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _controller,
                itemCount: onboardingSteps.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (_, i) {
                  final step = onboardingSteps[i];
                  // Scrollable so large text sizes never overflow.
                  return SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 8),
                    child: Column(children: [
                      const SizedBox(height: 16),
                      Stack(alignment: Alignment.center, children: [
                        const ExcludeSemantics(child: MeshMark(size: 180)),
                        ExcludeSemantics(child: Icon(step.icon, size: 56, color: Palette.text)),
                      ]),
                      const SizedBox(height: 32),
                      Semantics(
                        header: true,
                        child: Text(
                          step.title,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: -0.3),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        step.body,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Palette.muted, height: 1.45, fontSize: 16),
                      ),
                    ]),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
              child: Row(children: [
                Semantics(
                  label: 'Page ${_page + 1} of ${onboardingSteps.length}',
                  excludeSemantics: true,
                  child: Row(children: [
                    for (var i = 0; i < onboardingSteps.length; i++)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        margin: const EdgeInsets.only(right: 6),
                        width: i == _page ? 22 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: i == _page ? Palette.accent : Palette.hairline,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                  ]),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: _next,
                  style: FilledButton.styleFrom(minimumSize: const Size(120, 52)),
                  child: Text(_last ? 'Get started' : 'Next'),
                ),
              ]),
            ),
          ]),
        ),
      );
}
