import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:scanner_app/about_page.dart';
import 'package:scanner_app/theme.dart';
import 'package:scanner_app/viewer/sample.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('bundled sample is a well-formed GLB', () async {
    final d = await Directory.systemTemp.createTemp('sample');
    addTearDown(() => d.delete(recursive: true));
    final f = await sampleModelFile(d);
    final b = f.readAsBytesSync();
    final bd = ByteData.sublistView(b);
    expect(String.fromCharCodes(b.sublist(0, 4)), 'glTF');
    expect(bd.getUint32(4, Endian.little), 2);
    expect(bd.getUint32(8, Endian.little), b.length); // declared length matches the file
    final jsonLen = bd.getUint32(12, Endian.little);
    final doc = jsonDecode(utf8.decode(b.sublist(20, 20 + jsonLen))) as Map<String, dynamic>;
    expect((doc['meshes'] as List), isNotEmpty);
    // second call reuses the copy
    expect((await sampleModelFile(d)).path, f.path);
  });

  testWidgets('About shows version, privacy text and the intro shortcut', (t) async {
    PackageInfo.setMockInitialValues(
      appName: 'Meshwalk', packageName: 'x', version: '9.9.9', buildNumber: '99',
      buildSignature: '',
    );
    var intro = 0;
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: AboutPage(onShowIntro: () => intro++)));
    await t.pumpAndSettle();
    expect(find.text('Version 9.9.9 (99)'), findsOneWidget);
    expect(find.textContaining('No location'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Show the intro again'), 200);
    await t.tap(find.text('Show the intro again'));
    expect(intro, 1);
  });
}
