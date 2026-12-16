import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'progress.dart';
import 'report.dart';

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
  JobStatus({
    required this.id,
    required this.status,
    this.stage,
    this.error,
    this.created,
    this.quality,
    this.size,
    this.coverage,
    this.smallSize,
    this.objSize,
    this.report,
    this.eta,
  });

  final String id;
  final String status; // queued | running | done | failed
  final String? stage, error, quality;
  final DateTime? created;
  final int? size; // model bytes, once done

  /// Bytes of the phone-friendly model, when the server made one.
  final int? smallSize;

  /// Bytes of the OBJ + textures package for desktop tools, when the server made one.
  final int? objSize;

  /// Server's estimate of seconds left while running (from earlier builds), null when it has no data yet.
  final int? eta;

  /// Which photos were used (null on older servers and coverage checks).
  final ScanReport? report;

  /// For 'check' jobs: percent of the mesh that is good / weak / a gap.
  final Map<String, dynamic>? coverage;

  /// Rough share of a build that is done (0..1), null when the step is unknown.
  double? get progress => status == 'running' ? stageInfo(stage)?.fraction : null;

  bool get isActive => isProcessing || status == 'uploading';

  /// Server is working on it (an unfinished upload is not).
  bool get isProcessing => status == 'queued' || status == 'running';

  factory JobStatus.fromJson(Map<String, dynamic> j) => JobStatus(
    id: j['id'] as String,
    status: j['status'] as String,
    stage: j['stage'] as String?,
    error: j['error'] as String?,
    quality: j['quality'] as String?,
    size: (j['size'] as num?)?.toInt(),
    coverage: j['coverage'] as Map<String, dynamic>?,
    smallSize: (j['small_size'] as num?)?.toInt(),
    objSize: (j['obj_size'] as num?)?.toInt(),
    eta: (j['eta'] as num?)?.toInt(),
    report: ScanReport.fromJson(j['report']),
    created: j['created'] is num
        ? DateTime.fromMillisecondsSinceEpoch(((j['created'] as num) * 1000).round())
        : null,
  );

  String get label => switch (status) {
    'uploading' => 'Upload incomplete: tap upload to resume',
    'queued' => 'Queued on server',
    'running' => stageInfo(stage)?.label ?? 'Processing…',
    'done' => 'Model ready',
    _ => 'Failed: ${friendlyError(error).message}',
  };
}

class CloudException implements Exception {
  CloudException(this.message, {this.retryable = false, this.unauthorized = false, this.missing = false});
  final String message;

  /// The server answered 401: the token is wrong or was revoked.
  final bool unauthorized;

  /// The job is gone from the server (deleted, pruned or the server was wiped).
  final bool missing;

  /// Network trouble or a server hiccup (worth retrying), as opposed to a rejection.
  final bool retryable;
  @override
  String toString() => message;
}

class _OffsetMismatch implements Exception {
  _OffsetMismatch(this.offset);
  final int offset;
}

/// What a failed status poll means for the scan card.
enum PollIssue { offline, tokenRejected, goneFromServer, other }

PollIssue classifyPollError(CloudException e) => e.retryable
    ? PollIssue.offline
    : e.unauthorized
        ? PollIssue.tokenRejected
        : e.missing
            ? PollIssue.goneFromServer
            : PollIssue.other;

/// The server protocol version this app understands (server/server.py API_VERSION).
const supportedApi = 2;

/// Result of "Test connection": [ok] and one plain sentence for the user.
class ServerCheck {
  const ServerCheck(this.ok, this.message);
  final bool ok;
  final String message;
}

/// Pure so it can be tested: turn the /status answer into a sentence.
ServerCheck describeStatus(Map<String, dynamic> j) {
  final api = (j['api'] as num?)?.toInt();
  if (api != null && api > supportedApi) {
    return const ServerCheck(false, 'Connected, but this server is newer than the app. Update Meshwalk.');
  }
  final running = (j['running'] as num?)?.toInt() ?? 0, queued = (j['queued'] as num?)?.toInt() ?? 0;
  final free = (j['free_bytes'] as num?)?.toInt();
  final busy = running + queued == 0 ? 'idle' : '${running + queued} job${running + queued == 1 ? '' : 's'} in progress';
  final gb = free == null ? '' : ', ${(free / (1 << 30)).toStringAsFixed(free < (10 << 30) ? 1 : 0)} GB free';
  final low = free != null && free < (5 << 30) ? ' Disk space is low: large scans may be refused.' : '';
  return ServerCheck(true, 'Connected. The server is $busy$gb.$low');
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
      retryable: code >= 500,
      unauthorized: code == 401,
    );
  }

  Future<T> _guard<T>(Future<T> Function(HttpClient) body) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      return await body(c);
    } on SocketException {
      throw CloudException('Cannot reach the server. Check your connection and the server address in Server settings.', retryable: true);
    } on IOException {
      throw CloudException('The connection was interrupted. Check your connection and try again.', retryable: true);
    } finally {
      c.close(force: true);
    }
  }

  static const chunkSize = 4 << 20;

  /// Uploads [zip] in chunks and returns the job id. A dropped connection (screen
  /// lock, Wi-Fi blip) is retried by asking the server how much it has and
  /// continuing from there. Pass [resumeId] to continue an earlier, interrupted
  /// upload of the same file (even after an app restart); [onCreated] is called
  /// with the id of a newly started upload so the caller can remember it.
  Future<String> uploadResumable(
    File zip, {
    String? resumeId,
    Future<void> Function(String id)? onCreated,
    void Function(double)? onProgress,
    int maxRetries = 8,
    String? quality, // overrides the saved setting (e.g. 'check')
    Duration retryDelay = const Duration(seconds: 2),
  }) async {
    final size = await zip.length();
    var id = resumeId;
    var offset = 0;
    if (id != null) {
      final st = await _uploadState(id);
      if (st != null && st.size == size) {
        offset = st.offset;
      } else {
        id = null; // gone, or the zip changed since: start over
      }
    }
    if (id == null) {
      id = await _createUpload(size, quality ?? settings.quality);
      await onCreated?.call(id);
    }
    final file = await zip.open();
    try {
      var failures = 0;
      while (offset < size) {
        onProgress?.call(offset / size);
        try {
          await file.setPosition(offset);
          final bytes = await file.read(min(chunkSize, size - offset));
          final r = await _putChunk(id, offset, bytes);
          offset = r.offset;
          failures = 0;
          if (r.complete) break;
        } on _OffsetMismatch catch (e) {
          offset = e.offset; // server's count is the truth
        } on CloudException catch (e) {
          if (!e.retryable || ++failures > maxRetries) rethrow;
          await Future<void>.delayed(retryDelay * min(failures, 8));
          // The chunk may or may not have landed: ask before sending again.
          try {
            final st = await _uploadState(id);
            if (st != null) {
              offset = st.offset;
            } else if ((await status(id)).status != 'uploading') {
              break; // the last chunk landed and the job already started
            }
          } on CloudException catch (e2) {
            if (!e2.retryable) rethrow; // otherwise the next loop retries
          }
        }
      }
    } finally {
      await file.close();
    }
    onProgress?.call(1);
    return id;
  }

  Future<String> _createUpload(int size, String quality) => _guard((c) async {
    final req = await _open(
      c,
      'POST',
      _uri('/uploads', {'quality': quality, 'size': '$size'}),
    );
    final resp = await req.close();
    final body = await utf8.decodeStream(resp);
    if (resp.statusCode != 201) _fail(resp.statusCode, body);
    return (jsonDecode(body) as Map<String, dynamic>)['id'] as String;
  });

  /// How much of upload [id] the server holds; null if it is gone or already finished.
  Future<({int offset, int size})?> _uploadState(String id) =>
      _guard((c) async {
        final resp = await (await _open(c, 'GET', _uri('/uploads/$id'))).close();
        final body = await utf8.decodeStream(resp);
        if (resp.statusCode == 404) return null;
        if (resp.statusCode != 200) _fail(resp.statusCode, body);
        final j = jsonDecode(body) as Map<String, dynamic>;
        return (offset: j['offset'] as int, size: j['size'] as int);
      });

  Future<({int offset, bool complete})> _putChunk(
    String id,
    int offset,
    List<int> bytes,
  ) => _guard((c) async {
    final req = await _open(c, 'PUT', _uri('/uploads/$id'));
    req.headers.set('Upload-Offset', '$offset');
    req.headers.contentType = ContentType.binary;
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close();
    final body = await utf8.decodeStream(resp);
    if (resp.statusCode == 409) {
      throw _OffsetMismatch((jsonDecode(body) as Map)['offset'] as int);
    }
    if (resp.statusCode != 200) _fail(resp.statusCode, body);
    final j = jsonDecode(body) as Map<String, dynamic>;
    return (offset: j['offset'] as int, complete: j['complete'] == true);
  });

  Future<JobStatus> status(String id) => _guard((c) async {
    final resp = await (await _open(c, 'GET', _uri('/jobs/$id'))).close();
    final body = await utf8.decodeStream(resp);
    if (resp.statusCode == 404) {
      throw CloudException('Job no longer exists on the server', missing: true);
    }
    if (resp.statusCode != 200) _fail(resp.statusCode, body);
    return JobStatus.fromJson(jsonDecode(body) as Map<String, dynamic>);
  });

  /// Reachability, token and compatibility in one call, for the settings screen.
  Future<ServerCheck> check() async {
    try {
      return await _guard((c) async {
        final resp = await (await _open(c, 'GET', _uri('/status'))).close();
        final body = await utf8.decodeStream(resp);
        if (resp.statusCode == 401) {
          return const ServerCheck(false, 'The server is there, but it rejected the access token.');
        }
        if (resp.statusCode == 404) {
          // an older server without /status: reachable is all we can say
          final h = await (await _open(c, 'GET', _uri('/health'))).close();
          await h.drain<void>();
          return h.statusCode == 200
              ? const ServerCheck(true, 'Connected. This is an older server: it works, but some newer features are missing.')
              : const ServerCheck(false, 'Something answered, but it is not a Meshwalk server.');
        }
        if (resp.statusCode != 200) return ServerCheck(false, 'The server answered with an error (${resp.statusCode}).');
        return describeStatus(jsonDecode(body) as Map<String, dynamic>);
      });
    } on CloudException catch (e) {
      return ServerCheck(false, "Can't reach the server. Check the address and your connection. (${e.message})");
    } on FormatException {
      return const ServerCheck(false, 'Something answered, but it is not a Meshwalk server.');
    }
  }

  /// Every job on the server, newest first.
  Future<List<JobStatus>> listJobs() => _guard((c) async {
        final resp = await (await _open(c, 'GET', _uri('/jobs'))).close();
        final body = await utf8.decodeStream(resp);
        if (resp.statusCode != 200) {
          _fail(resp.statusCode, body);
        }
        return (jsonDecode(body) as List)
            .map((e) => JobStatus.fromJson(e as Map<String, dynamic>))
            .toList();
      });

  /// Re-queues a failed job. [restart] discards its intermediate results and starts over.
  Future<void> retryJob(String id, {bool restart = false}) => _guard((c) async {
    final req = await _open(
      c,
      'POST',
      _uri('/jobs/$id/retry', restart ? {'restart': '1'} : null),
    );
    final resp = await req.close();
    final body = await utf8.decodeStream(resp);
    if (resp.statusCode != 202) _fail(resp.statusCode, body);
  });

  Future<void> deleteJob(String id) => _guard((c) async {
        final resp = await (await _open(c, 'DELETE', _uri('/jobs/$id'))).close();
        final body = await utf8.decodeStream(resp);
        if (resp.statusCode != 200) {
          _fail(resp.statusCode, body);
        }
      });

  /// The phone-friendly model (small textures) if the server has one, else the full
  /// model. Returns true when the small one was used.
  Future<bool> downloadViewModel(String id, File dest) async {
    try {
      await downloadModel(id, dest, small: true);
      return true;
    } on CloudException catch (e) {
      if (e.retryable) rethrow;
      await downloadModel(id, dest);
      return false;
    }
  }

  /// OBJ + MTL + textures as a zip, for desktop tools. Throws if the server has none.
  Future<File> downloadObj(String id, File dest) => _download('/jobs/$id/model_obj.zip', dest);

  Future<File> downloadModel(String id, File dest, {bool small = false}) =>
      _download('/jobs/$id/${small ? 'model_small.glb' : 'model.glb'}', dest);

  Future<File> _download(String path, File dest) => _guard((c) async {
    final resp = await (await _open(
      c,
      'GET',
      _uri(path),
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
