import 'dart:convert';
import 'dart:io';

/// Server connection settings, persisted as settings.json next to the sessions.
class CloudSettings {
  const CloudSettings({
    this.url = '',
    this.token = '',
    this.quality = 'medium',
  });

  final String url, token, quality;
  bool get configured => url.isNotEmpty;

  Map<String, dynamic> toJson() => {
    'url': url,
    'token': token,
    'quality': quality,
  };

  factory CloudSettings.fromJson(Map<String, dynamic> j) => CloudSettings(
    url: (j['url'] as String?) ?? '',
    token: (j['token'] as String?) ?? '',
    quality: (j['quality'] as String?) ?? 'medium',
  );

  static Future<CloudSettings> load(File f) async {
    try {
      return CloudSettings.fromJson(
        jsonDecode(await f.readAsString()) as Map<String, dynamic>,
      );
    } catch (_) {
      return const CloudSettings();
    }
  }

  Future<void> save(File f) => f.writeAsString(jsonEncode(toJson()));
}

class JobStatus {
  JobStatus({required this.id, required this.status, this.stage, this.error});

  final String id;
  final String status; // queued | running | done | failed
  final String? stage, error;

  bool get isActive => status == 'queued' || status == 'running';

  factory JobStatus.fromJson(Map<String, dynamic> j) => JobStatus(
    id: j['id'] as String,
    status: j['status'] as String,
    stage: j['stage'] as String?,
    error: j['error'] as String?,
  );

  String get label => switch (status) {
    'queued' => 'Queued on server',
    'running' => stage == null ? 'Processing…' : 'Processing: $stage',
    'done' => 'Model ready',
    _ => 'Failed${error == null ? '' : ': $error'}',
  };
}

class CloudException implements Exception {
  CloudException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Minimal client for server/server.py (dart:io only, no extra dependencies).
class ScannerClient {
  ScannerClient(this.settings);

  final CloudSettings settings;

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = Uri.parse(
      settings.url.contains('://') ? settings.url : 'http://${settings.url}',
    );
    return base.replace(
      path: '${base.path.replaceAll(RegExp(r'/+$'), '')}$path',
      queryParameters: query,
    );
  }

  Future<HttpClientRequest> _open(HttpClient c, String method, Uri uri) async {
    final req = await c.openUrl(method, uri);
    if (settings.token.isNotEmpty) {
      req.headers.set('Authorization', 'Bearer ${settings.token}');
    }
    return req;
  }

  Never _fail(int code, String body) {
    String detail = body;
    try {
      detail = (jsonDecode(body) as Map)['error'].toString();
    } catch (_) {}
    throw CloudException(
      code == 401
          ? 'Server rejected the token (401)'
          : 'Server error $code: $detail',
    );
  }

  Future<T> _guard<T>(Future<T> Function(HttpClient) body) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      return await body(c);
    } on SocketException catch (e) {
      throw CloudException('Cannot reach server: ${e.message}');
    } on HttpException catch (e) {
      throw CloudException('Network error: ${e.message}');
    } finally {
      c.close(force: true);
    }
  }

  /// Streams [zip] to the server; returns the new job id. [onProgress] gets 0..1.
  Future<String> upload(File zip, {void Function(double)? onProgress}) =>
      _guard((c) async {
        final total = await zip.length();
        final req = await _open(
          c,
          'POST',
          _uri('/jobs', {'quality': settings.quality}),
        );
        req.headers.contentType = ContentType('application', 'zip');
        req.contentLength = total;
        var sent = 0;
        await req.addStream(
          zip.openRead().map((chunk) {
            sent += chunk.length;
            onProgress?.call(sent / total);
            return chunk;
          }),
        );
        final resp = await req.close();
        final body = await utf8.decodeStream(resp);
        if (resp.statusCode != 202) _fail(resp.statusCode, body);
        return (jsonDecode(body) as Map<String, dynamic>)['id'] as String;
      });

  Future<JobStatus> status(String id) => _guard((c) async {
    final resp = await (await _open(c, 'GET', _uri('/jobs/$id'))).close();
    final body = await utf8.decodeStream(resp);
    if (resp.statusCode == 404) {
      throw CloudException('Job no longer exists on the server');
    }
    if (resp.statusCode != 200) _fail(resp.statusCode, body);
    return JobStatus.fromJson(jsonDecode(body) as Map<String, dynamic>);
  });

  Future<File> downloadModel(String id, File dest) => _guard((c) async {
    final resp = await (await _open(
      c,
      'GET',
      _uri('/jobs/$id/model.glb'),
    )).close();
    if (resp.statusCode != 200) {
      _fail(resp.statusCode, await utf8.decodeStream(resp));
    }
    final tmp = File('${dest.path}.part');
    final sink = tmp.openWrite();
    try {
      await resp.pipe(sink);
    } catch (_) {
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }
    return tmp.rename(dest.path);
  });
}
