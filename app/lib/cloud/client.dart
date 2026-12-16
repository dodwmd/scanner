import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'progress.dart';
import 'sync.dart';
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
    this.photosHave,
    this.photosTotal,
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

  /// While a scan is being synced: photos the server holds, out of the photos in the scan.
  final int? photosHave, photosTotal;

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
    photosHave: (j['photos_have'] as num?)?.toInt(),
    photosTotal: (j['photos_total'] as num?)?.toInt(),
    report: ScanReport.fromJson(j['report']),
    created: j['created'] is num
        ? DateTime.fromMillisecondsSinceEpoch(((j['created'] as num) * 1000).round())
        : null,
  );

  String get label => switch (status) {
    'uploading' => photosTotal == null
        ? 'Upload incomplete: tap upload to resume'
        : 'Upload incomplete: $photosHave of $photosTotal photos sent. Tap upload to resume',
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

class _ChecksumMismatch implements Exception {}

class _StillMissing implements Exception {}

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
const supportedApi = 3;

/// Oldest server this app can use: photos are synced file by file, which servers before api 3 lack.
const minServerApi = 3;

/// Result of "Test connection": [ok] and one plain sentence for the user.
class ServerCheck {
  const ServerCheck(this.ok, this.message);
  final bool ok;
  final String message;
}

/// Pure so it can be tested: turn the /status answer into a sentence.
ServerCheck describeStatus(Map<String, dynamic> j) {
  final api = (j['api'] as num?)?.toInt();
  if (api != null && api < minServerApi) {
    return const ServerCheck(false, 'This server is too old for this version of Meshwalk. Update the server.');
  }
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

  /// Makes the server hold exactly [files] for this scan, sending only what it lacks, one file at a time.
  /// A file that is cut off continues from the bytes the server kept; every file is checked by hash on
  /// the server and only then put in place, so a failure loses at most the file in flight.
  ///
  /// Pass [resumeId] to sync into an existing job (a retry after an interruption, or more photos for a
  /// scan that was already built); a new job is created if it is gone. [onCreated] gets the id of a newly
  /// created job so the caller can remember it at once. Returns the job id; call [build] next.
  Future<String> syncScan(
    List<SyncFile> files, {
    String? resumeId,
    Future<void> Function(String id)? onCreated,
    void Function(SyncProgress)? onProgress,
    String? quality, // overrides the saved setting (e.g. 'check')
    int maxRetries = 8,
    Duration retryDelay = const Duration(seconds: 2),
  }) async {
    final q = quality ?? settings.quality;
    final body = manifestJson(files);
    SyncPlan? plan;
    if (resumeId != null) {
      try {
        plan = await _postManifest('/scans/$resumeId/manifest', body);
      } on CloudException catch (e) {
        if (!e.missing) rethrow; // a scan that is building cannot take photos; gone means start again
      }
    }
    if (plan == null) {
      plan = await _postManifest('/scans', body, {'quality': q});
      await onCreated?.call(plan.id);
    }
    final id = plan.id;
    final pending = plan.missing.toSet();
    var sentPhotos = 0, doneBytes = 0; // finished files this run
    void report(int fileBytes) => onProgress?.call(
      progressFor(files, pending, sentPhotos: sentPhotos, sentBytes: doneBytes + fileBytes),
    );
    report(0);
    for (final f in plan.toSend(files)) {
      var failures = 0;
      var offset = (plan.partial[f.name] ?? 0).clamp(0, f.size - 1); // bytes of this file the server already holds
      while (true) {
        try {
          var sent = 0; // bytes written in this attempt
          final r = await _putFile(id, f, offset, (n) => report(offset + (sent += n)));
          if (r.complete) break;
          offset = r.offset;
        } on _OffsetMismatch catch (e) {
          offset = e.offset; // the server's count is the truth
          if (++failures > maxRetries) {
            throw CloudException('The server and the phone disagree about a photo. Tap upload to try again.', retryable: true);
          }
        } on _ChecksumMismatch {
          offset = 0; // the server dropped the damaged copy: send the whole file again
          if (++failures > maxRetries) {
            throw CloudException('A photo kept arriving damaged. Check your connection and try again.', retryable: true);
          }
        } on CloudException catch (e) {
          if (!e.retryable || ++failures > maxRetries) rethrow;
          await Future<void>.delayed(retryDelay * min(failures, 8));
          // The bytes may or may not have landed: ask before sending again.
          try {
            offset = await _fileState(id, f.name);
            if (offset >= f.size) break;
          } on CloudException catch (e2) {
            if (!e2.retryable) rethrow; // otherwise the next loop retries
          }
        }
        report(offset);
      }
      pending.remove(f.name);
      doneBytes += f.size;
      if (f.isPhoto) sentPhotos++;
      report(0);
    }
    return id;
  }

  /// Starts the reconstruction of a fully synced scan. If the server says something is still missing
  /// (it was cleaned up meanwhile) the files are synced once more and the build asked for again.
  Future<void> build(String id, {String? quality, List<SyncFile>? files}) async {
    for (var attempt = 0;; attempt++) {
      try {
        await _guard((c) async {
          final req = await _open(c, 'POST', _uri('/scans/$id/build', {'quality': ?quality}));
          final resp = await req.close();
          final body = await utf8.decodeStream(resp);
          if (resp.statusCode == 202) return;
          if (resp.statusCode == 409 && jsonDecode(body) is Map && (jsonDecode(body) as Map)['missing'] != null) {
            throw _StillMissing();
          }
          _fail(resp.statusCode, body);
        });
        return;
      } on _StillMissing {
        if (files == null || attempt >= 1) {
          throw CloudException('Some photos have not reached the server yet. Tap upload again.', retryable: true);
        }
        await syncScan(files, resumeId: id, quality: quality);
      }
    }
  }

  Future<SyncPlan> _postManifest(String path, String body, [Map<String, String>? query]) => _guard((c) async {
    final bytes = utf8.encode(body);
    final req = await _open(c, 'POST', _uri(path, query));
    req.headers.contentType = ContentType.json;
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close();
    final text = await utf8.decodeStream(resp);
    if (resp.statusCode == 404) throw CloudException('Job no longer exists on the server', missing: true);
    if (resp.statusCode != 200 && resp.statusCode != 201) _fail(resp.statusCode, text);
    return SyncPlan.fromJson(jsonDecode(text) as Map<String, dynamic>);
  });

  /// How many bytes of [name] the server holds (all of them once it is verified and in place).
  Future<int> _fileState(String id, String name) => _guard((c) async {
    final resp = await (await _open(c, 'GET', _uri('/scans/$id/files', {'name': name}))).close();
    final body = await utf8.decodeStream(resp);
    if (resp.statusCode != 200) _fail(resp.statusCode, body);
    return (jsonDecode(body) as Map<String, dynamic>)['offset'] as int;
  });

  /// How long a photo may make no progress at all before the connection is given up on (a phone that
  /// lost signal can leave a socket "open" for minutes). The retry then continues from the server's offset.
  static Duration stallTimeout = const Duration(seconds: 30); // settable so tests need not wait

  Future<({int offset, bool complete})> _putFile(String id, SyncFile f, int offset, void Function(int) onSent) =>
      _guard((c) async {
        Timer? watchdog;
        void arm() {
          watchdog?.cancel();
          watchdog = Timer(stallTimeout, () => c.close(force: true));
        }

        try {
          arm();
          final req = await _open(c, 'PUT', _uri('/scans/$id/files', {'name': f.name}));
          req.headers.set('Upload-Offset', '$offset');
          req.headers.contentType = ContentType.binary;
          req.contentLength = f.size - offset;
          await req.addStream(f.open(offset).map((chunk) {
            arm();
            onSent(chunk.length);
            return chunk;
          }));
          final resp = await req.close();
          arm();
          final body = await utf8.decodeStream(resp);
          return _putAnswer(resp.statusCode, body);
        } finally {
          watchdog?.cancel();
        }
      });

  ({int offset, bool complete}) _putAnswer(int code, String body) {
    if (code == 409) {
      final j = jsonDecode(body) as Map;
      if (j['offset'] is int) throw _OffsetMismatch(j['offset'] as int);
      throw CloudException('The server is busy with this photo. Try again.', retryable: true);
    }
    if (code == 422) throw _ChecksumMismatch();
    if (code != 200) _fail(code, body);
    final j = jsonDecode(body) as Map<String, dynamic>;
    return (offset: j['offset'] as int, complete: j['complete'] == true);
  }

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
              ? const ServerCheck(false, 'This server is too old for this version of Meshwalk. Update the server.')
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
