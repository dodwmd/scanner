import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'theme.dart';

/// Version, a plain-language privacy summary, open-source licences, intro replay.
class AboutPage extends StatelessWidget {
  const AboutPage({super.key, required this.onShowIntro});
  final VoidCallback onShowIntro;

  static const privacySections = <(String, String)>[
    ('On your phone', 'Scans (photos plus a small note per photo: time, compass direction, a sharpness score) '
        'are kept in the app\'s private storage. Deleting a scan removes it from the phone.'),
    ('When you upload', 'Only when you tap upload or check coverage, the photos of that scan and their notes are '
        'sent to the server you set in Server settings. The server builds the 3D model and sends it back. '
        'Delete the job from the server screen when you no longer need it.'),
    ('What we do not collect', 'No location, no contacts, no account, no ads, no analytics or tracking.'),
    ('Your server', 'If your server address starts with http:// instead of https://, photos and your access token '
        'are not encrypted on the way. Use https:// whenever you can.'),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('About Meshwalk')),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            const Row(children: [
              MeshMark(size: 56),
              SizedBox(width: 16),
              Expanded(
                child: Text('Meshwalk', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
              ),
            ]),
            const SizedBox(height: 6),
            FutureBuilder<PackageInfo>(
              future: PackageInfo.fromPlatform(),
              builder: (_, snap) => Text(
                snap.hasData ? 'Version ${snap.data!.version} (${snap.data!.buildNumber})' : '',
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ),
            const SizedBox(height: 24),
            Semantics(
              header: true,
              child: const Text('Privacy', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(height: 8),
            for (final (title, body) in privacySections) ...[
              const SizedBox(height: 10),
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(body, style: const TextStyle(color: Palette.muted, height: 1.45)),
            ],
            const SizedBox(height: 24),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.slideshow),
              title: const Text('Show the intro again'),
              onTap: onShowIntro,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.description_outlined),
              title: const Text('Open-source licences'),
              onTap: () => showLicensePage(context: context, applicationName: 'Meshwalk'),
            ),
          ],
        ),
      );
}
