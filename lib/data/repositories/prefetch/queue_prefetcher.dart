import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/auth_state.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/settings/prefetch.dart';
import 'package:crossonic/data/repositories/settings/transcoding.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:rxdart/rxdart.dart';

class _PrefetchException implements Exception {
  final String message;

  _PrefetchException(this.message);

  @override
  String toString() => "PrefetchException: $message";
}

class _PrefetchTask {
  final Song song;
  final String transcodeTag;
  final String cacheDirectory;

  bool canceled = false;
  int received = 0;
  bool canResume = false;
  void Function()? abort;

  _PrefetchTask({
    required this.song,
    required this.transcodeTag,
    required this.cacheDirectory,
  });
}

class QueuePrefetcher extends ChangeNotifier implements LocalSongSource {
  static const Duration _stallTimeout = Duration(seconds: 20);
  static const Duration _connectTimeout = Duration(seconds: 15);

  final AuthRepository _auth;
  final SubsonicService _subsonic;
  final SongDownloader _songDownloader;
  final QueueManager _queue;
  final PrefetchSettings _settings;
  final TranscodingSettings _transcoding;

  final http.Client _client = http.Client();
  final Random _rand = Random();

  final StreamController<Song> _songCachedController =
      StreamController.broadcast();

  Stream<Song> get songCached => _songCachedController.stream;

  final StreamController<String> _songRemovedFromCacheController =
      StreamController.broadcast();

  Stream<String> get songRemovedFromCache =>
      _songRemovedFromCacheController.stream;

  final BehaviorSubject<String?> _currentDownloadSongId =
      BehaviorSubject.seeded(null);

  ValueStream<String?> get currentDownloadSongId =>
      _currentDownloadSongId.stream;

  String? _dir;
  String? _cacheAccountKey;

  bool _throttled = false;
  bool _enabledByPlayer = true;

  String? _format;
  int? _maxBitRate;

  List<Song> _prioWindow = [];
  List<Song> _regularWindow = [];

  // song id -> selected persistent transcoding variant
  final Map<String, String> _cached = {};
  // song id -> all persistent transcoding variants available on disk
  final Map<String, Set<String>> _cachedVariants = {};

  // song id -> in-flight download task
  final Map<String, _PrefetchTask> _tasks = {};

  // song id -> transcode tag of a kept, resumable .part file that a future
  // task can continue from instead of restarting (survives throttling and
  // other transient cancellations)
  final Map<String, String> _partial = {};

  QueuePrefetcher({
    required this._auth,
    required this._subsonic,
    required this._songDownloader,
    required this._queue,
    required this._settings,
    required this._transcoding,
  }) {
    _queue.addListener(_scheduleWindowUpdate);
    _settings.addListener(_onSettingsChanged);
    _transcoding.addListener(_updateTranscoding);
    _auth.addListener(_onAuthChanged);
  }

  Future<void> init() async {
    if (kIsWeb) return;
    await _initializeCacheDirectory();
    await _updateTranscoding();
    await _scanCache();
    _scheduleWindowUpdate();
  }

  Future<void> _initializeCacheDirectory() async {
    if (!_auth.isAuthenticated) return;
    final auth = _auth.con.auth as AuthState;
    final accountKey = sha256
        .convert(
          utf8.encode("${_auth.con.baseUri.toString()}|${auth.username}"),
        )
        .toString();
    if (_cacheAccountKey == accountKey && _dir != null) return;

    _cancelAllTasks();
    _cached.clear();
    _cachedVariants.clear();
    _partial.clear();
    _cacheAccountKey = accountKey;
    final supportDir = await getApplicationSupportDirectory();
    _dir = path.join(supportDir.path, "track_cache", accountKey);
    await Directory(_dir!).create(recursive: true);
    Log.debug("persistent track cache initialized for account $accountKey");
  }

  Future<void> _scanCache() async {
    if (kIsWeb || _dir == null) return;
    _cached.clear();
    _cachedVariants.clear();
    final directory = Directory(_dir!);
    if (!await directory.exists()) {
      await directory.create(recursive: true);
      return;
    }

    final found = <String, Map<String, DateTime>>{};
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = path.basename(entity.path);
      if (name.endsWith(".part")) {
        // Keep partial files belonging to active tasks; stale partials from a
        // previous process cannot be resumed safely and are removed.
        final partialName = name.substring(0, name.length - ".part".length);
        final parsedPartial = _parseCacheFileName(partialName);
        final belongsToActiveTask =
            parsedPartial != null && _tasks.containsKey(parsedPartial.id);
        if (!belongsToActiveTask) await _deleteFile(entity.path);
        continue;
      }
      final parsed = _parseCacheFileName(name);
      if (parsed == null) continue;
      DateTime modified;
      try {
        modified = await entity.lastModified();
      } catch (_) {
        continue;
      }
      found.putIfAbsent(parsed.id, () => <String, DateTime>{})[parsed.tag] =
          modified;
    }

    for (final entry in found.entries) {
      final variants = entry.value;
      _cachedVariants[entry.key] = variants.keys.toSet();
      final selectedTag = variants.containsKey(_currentProfileTag)
          ? _currentProfileTag
          : variants.entries
                .reduce((a, b) => a.value.isAfter(b.value) ? a : b)
                .key;
      _cached[entry.key] = selectedTag;
    }
    Log.debug(
      "persistent track cache restored: ${_cached.length} track(s), "
      "profile=$_currentProfileTag",
    );
    await _enforceCacheLimit();
    notifyListeners();
  }

  String get _currentProfileTag =>
      "${_format ?? 'default'}-${_maxBitRate ?? 0}";

  ({String id, String tag})? _parseCacheFileName(String name) {
    final match = RegExp(r"^(.*)-(default|raw|mp3|opus|vorbis)-(\d+)$")
        .firstMatch(name);
    if (match == null || match.group(1)!.isEmpty) return null;
    return (id: match.group(1)!, tag: "${match.group(2)}-${match.group(3)}");
  }

  bool get _canDownload => _downloadBlockedReason == null;

  String? get _downloadBlockedReason {
    if (kIsWeb) return "web";
    if (!_settings.enabled) return "disabled in settings";
    if (!_enabledByPlayer) return "disabled by player";
    if (_throttled) return "throttled";
    if (!_auth.isAuthenticated) return "not authenticated";
    if (_dir == null) return "cache dir not ready";
    return null;
  }

  @override
  bool isDownloaded(String id) => !kIsWeb && _cached.containsKey(id);

  @override
  String? getPath(String id) {
    if (kIsWeb || _dir == null) return null;
    final tag = _cached[id];
    if (tag == null) return null;
    final filePath = _finalPath(id, tag);
    final file = File(filePath);
    if (!file.existsSync()) {
      final variants = _cachedVariants[id] ?? <String>{};
      variants.remove(tag);
      for (final variant in variants) {
        final alternativePath = _finalPath(id, variant);
        final alternativeFile = File(alternativePath);
        if (!alternativeFile.existsSync()) continue;
        _cached[id] = variant;
        unawaited(_touchCacheFile(alternativeFile));
        return alternativePath;
      }
      _cached.remove(id);
      _cachedVariants.remove(id);
      return null;
    }
    // File modification time doubles as the persistent LRU access timestamp.
    unawaited(_touchCacheFile(file));
    return filePath;
  }

  Future<void> _touchCacheFile(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } catch (_) {}
  }

  void enable() {
    if (_enabledByPlayer) return;
    Log.debug("prefetch enabled by player");
    _enabledByPlayer = true;
    _scheduleReconcile();
  }

  void disable() {
    if (!_enabledByPlayer) return;
    Log.debug(
      "prefetch disabled by player, canceling ${_tasks.length} task(s)",
    );
    _enabledByPlayer = false;
    _cancelAllTasks();
  }

  void setThrottled(bool throttled) {
    if (_throttled == throttled) return;
    Log.debug("prefetch throttled=$throttled");
    _throttled = throttled;
    if (throttled) {
      _cancelAllTasks();
    } else {
      _scheduleReconcile();
    }
  }

  void _onSettingsChanged() {
    if (!_settings.enabled) {
      // Disabling prefetching must not delete the persistent playback cache.
      _cancelAllTasks();
      unawaited(_enforceCacheLimit());
    } else {
      unawaited(_scanCache());
    }
    _scheduleWindowUpdate();
    _scheduleReconcile();
  }

  void _onAuthChanged() {
    if (_auth.isAuthenticated) {
      Log.trace("prefetch auth changed: authenticated");
      unawaited(_restoreAuthenticatedCache());
    } else {
      Log.debug("prefetch auth changed: logged out");
      _prioWindow = [];
      _regularWindow = [];
      _cancelAllTasks();
      _cached.clear();
      _cachedVariants.clear();
      _partial.clear();
      _dir = null;
      _cacheAccountKey = null;
      notifyListeners();
    }
  }

  Future<void> _restoreAuthenticatedCache() async {
    await _initializeCacheDirectory();
    await _updateTranscoding();
    await _scanCache();
    _scheduleWindowUpdate();
  }

  Future<void> _updateTranscoding() async {
    final (codec, bitRate) = await _transcoding.activeTranscoding();
    final format = codec != TranscodingCodec.serverDefault ? codec.name : null;
    final maxBitRate = codec != TranscodingCodec.raw ? bitRate : null;
    if (_format == format && _maxBitRate == maxBitRate) return;
    _format = format;
    _maxBitRate = maxBitRate;
    Log.debug("prefetch transcoding profile changed to $_currentProfileTag");
    if (_dir != null) await _scanCache();
    notifyListeners();
    _scheduleReconcile();
  }

  Timer? _windowDebounce;

  void _scheduleWindowUpdate() {
    if (kIsWeb) return;
    _windowDebounce?.cancel();
    _windowDebounce = Timer(const Duration(milliseconds: 400), _updateWindow);
  }

  Future<void> _updateWindow() async {
    if (!_auth.isAuthenticated) {
      _prioWindow = [];
      _regularWindow = [];
      _scheduleReconcile();
      return;
    }
    final count = _settings.count;
    final priority = (await _queue.getPrioritySongs(limit: count)).toList();
    final remaining = count - priority.length;
    var regular = <Song>[];
    if (remaining > 0) {
      final offset = _queue.currentIndex + 1;
      if (offset >= 0) {
        regular = (await _queue.getRegularSongs(
          limit: remaining,
          offset: offset,
        )).toList();
      }
    }
    _prioWindow = priority;
    _regularWindow = regular;
    Log.trace(
      "prefetch window updated: prio=${priority.length} regular=${regular.length} "
      "(count=$count)",
    );
    _scheduleReconcile();
  }

  Future<void> clear() async {
    Log.debug(
      "prefetch clear (cached=${_cached.length}, tasks=${_tasks.length})",
    );
    _cancelAllTasks();

    final currentId = _queue.current.value?.id;

    for (final id in _cached.keys.toList()) {
      if (id == currentId) continue;
      _cached.remove(id);
      _cachedVariants.remove(id);
      _songRemovedFromCacheController.add(id);
    }
    _partial.clear();

    if (_dir != null) {
      try {
        await for (final entry in Directory(_dir!).list()) {
          final name = path.basename(entry.path);
          final cacheName =
              name.endsWith(".part") ? name.substring(0, name.length - 5) : name;
          final parsed = _parseCacheFileName(cacheName);
          if (currentId != null && parsed?.id == currentId) continue;
          try {
            await entry.delete(recursive: true);
          } catch (_) {}
        }
      } catch (_) {}
    }

    notifyListeners();
  }

  Timer? _reconcileDebounce;

  void _scheduleReconcile() {
    if (kIsWeb) return;
    _reconcileDebounce?.cancel();
    _reconcileDebounce = Timer(const Duration(milliseconds: 300), _reconcile);
  }

  void _reconcile() {
    if (kIsWeb || _dir == null) return;

    final blockedReason = _downloadBlockedReason;
    if (blockedReason != null) {
      if (_tasks.isNotEmpty) {
        Log.debug(
          "prefetch reconcile blocked ($blockedReason), "
          "canceling ${_tasks.length} task(s)",
        );
      }
      _cancelAllTasks();
      return;
    }

    final activeTag = _currentProfileTag;

    final desired = _desiredSongs();
    final desiredIds = desired.map((s) => s.id).toSet();

    Log.trace(
      "prefetch reconcile: desired=${desiredIds.length} tag=$activeTag "
      "tasks=${_tasks.length} cached=${_cached.length} partial=${_partial.length}",
    );

    for (final id in _tasks.keys.toList()) {
      if (!desiredIds.contains(id) || _tasks[id]!.transcodeTag != activeTag) {
        _cancelTask(id);
      }
    }

    for (final id in _partial.keys.toList()) {
      if (_tasks.containsKey(id)) continue;
      if (!desiredIds.contains(id) || _partial[id] != activeTag) {
        _discardPartial(id);
      }
    }

    for (final song in desired) {
      if (_tasks.isNotEmpty) break;
      final id = song.id;
      if (_songDownloader.isDownloaded(id)) continue;
      if (_cached.containsKey(id)) continue;
      if (_tasks.containsKey(id)) continue;
      _startTask(song, activeTag);
    }
  }

  List<Song> _desiredSongs() {
    final desired = <Song>[];
    for (final s in _prioWindow) {
      if (desired.length >= _settings.count) break;
      desired.add(s);
    }
    for (final s in _regularWindow) {
      if (desired.length >= _settings.count) break;
      desired.add(s);
    }
    return desired;
  }

  void _discardPartial(String id) {
    final tag = _partial.remove(id);
    if (tag != null) {
      Log.trace("prefetch discard partial $id ($tag)");
      _deleteFile(_partPath(id, tag));
    }
  }

  void _startTask(Song song, String transcodeTag) {
    final task = _PrefetchTask(
      song: song,
      transcodeTag: transcodeTag,
      cacheDirectory: _dir!,
    );
    if (_partial[song.id] == transcodeTag) {
      task.canResume = true;
    }
    _tasks[song.id] = task;
    Log.debug(
      "prefetch enqueue ${song.id} tag=$transcodeTag"
      "${task.canResume ? ' resumable' : ''}",
    );
    _runTask(task);
  }

  void _cancelTask(String id) {
    final task = _tasks.remove(id);
    if (task == null) return;
    Log.trace("prefetch cancel $id (received ${task.received} bytes)");
    task.canceled = true;
    task.abort?.call();
  }

  void _cancelAllTasks() {
    for (final id in _tasks.keys.toList()) {
      _cancelTask(id);
    }
  }

  Future<void> _runTask(_PrefetchTask task) async {
    final id = task.song.id;
    int attempt = 0;
    bool completed = false;
    try {
      while (!task.canceled) {
        if (!_canDownload || task.transcodeTag != _currentProfileTag) break;

        if (await _isOffline()) {
          await _waitForConnectivity(task);
          if (task.canceled) break;
          continue;
        }

        try {
          if (await _attemptDownload(task)) {
            if (task.cacheDirectory != _dir) break;
            _cached[id] = task.transcodeTag;
            _cachedVariants.putIfAbsent(id, () => <String>{})
                .add(task.transcodeTag);
            completed = true;
            Log.debug(
              "prefetch completed $id (${task.transcodeTag}, "
              "${task.received} bytes, ${attempt + 1} attempt(s))",
            );
            await _enforceCacheLimit();
            if (_cached[id] == task.transcodeTag) {
              _songCachedController.add(task.song);
            }
            notifyListeners();
            break;
          }
          if (task.canceled) break;
        } catch (e) {
          if (task.canceled) break;
          Log.warn(
            "prefetch attempt ${attempt + 1} failed for $id: "
            "${SubsonicService.sanitizeException(e)}",
          );
        }

        attempt++;
        final backoff = _backoff(attempt);
        Log.debug(
          "prefetch retry $id in ${backoff.inMilliseconds}ms (attempt $attempt)",
        );
        await _delay(backoff, task);
      }
    } finally {
      // only clear tracking if this task is still the active one; a cancel
      // may have already removed it and started a replacement for the same id
      if (identical(_tasks[id], task)) _tasks.remove(id);
      if (completed) {
        _partial.remove(id);
      } else if (task.cacheDirectory == _dir &&
          task.transcodeTag == _currentProfileTag &&
          task.canResume &&
          _desiredSongs().any((s) => s.id == id)) {
        // keep the partial file so a future task can resume it instead of
        // restarting from scratch (e.g. after throttling or a brief stall)
        _partial[id] = task.transcodeTag;
        Log.trace(
          "prefetch keep partial $id (${task.received} bytes) for resume",
        );
      } else {
        _partial.remove(id);
        await _deleteFile(
          path.join(task.cacheDirectory, "$id-${task.transcodeTag}.part"),
        );
      }
      _scheduleReconcile();
    }
  }

  Future<bool> _attemptDownload(_PrefetchTask task) async {
    final id = task.song.id;
    final partFile = File(
      path.join(task.cacheDirectory, "$id-${task.transcodeTag}.part"),
    );

    int received = 0;
    bool append = false;
    if (task.canResume && await partFile.exists()) {
      final existing = await partFile.length();
      if (existing > 0) {
        received = existing;
        append = true;
      }
    }
    if (!append) {
      task.received = 0;
      task.canResume = false;
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
    }

    _currentDownloadSongId.add(id);
    try {
      final request = http.Request("GET", _streamUriFor(id));
      if (append && received > 0) {
        request.headers["range"] = "bytes=$received-";
      }

      final response = await _client.send(request).timeout(_connectTimeout);

      if (task.canceled) {
        response.stream.drain<void>().catchError((_) {});
        return false;
      }

      if (append && received > 0 && response.statusCode != 206) {
        append = false;
        received = 0;
        task.received = 0;
        task.canResume = false;
      }
      if (!append && response.statusCode != 200) {
        response.stream.drain<void>().catchError((_) {});
        throw _PrefetchException("unexpected status ${response.statusCode}");
      }

      int? declaredTotal;
      if (response.statusCode == 206) {
        declaredTotal = _parseContentRangeTotal(
          response.headers["content-range"],
        );
      } else if (response.contentLength != null) {
        declaredTotal = response.contentLength;
      }
      final acceptRanges =
          (response.headers["accept-ranges"]?.toLowerCase() ?? "") == "bytes";
      task.canResume = acceptRanges && declaredTotal != null;

      Log.debug(
        "prefetch download $id status=${response.statusCode} "
        "${append ? 'resume from $received' : 'fresh'} "
        "total=${declaredTotal ?? 'unknown'}",
      );

      try {
        await partFile.parent.create(recursive: true);
      } catch (_) {}
      final sink = partFile.openWrite(
        mode: append ? FileMode.writeOnlyAppend : FileMode.writeOnly,
      );

      final completer = Completer<bool>();
      final started = DateTime.now();
      final cap = _totalTimeCap(task.song.duration);
      Timer? stall;
      StreamSubscription<List<int>>? sub;

      void finish(bool ok, [Object? err]) {
        stall?.cancel();
        final s = sub;
        sub = null;
        s?.cancel();
        if (!completer.isCompleted) {
          if (err != null) {
            completer.completeError(err);
          } else {
            completer.complete(ok);
          }
        }
      }

      void resetStall() {
        stall?.cancel();
        stall = Timer(
          _stallTimeout,
          () => finish(false, _PrefetchException("stall")),
        );
      }

      task.abort = () => finish(false);
      resetStall();
      sink.done.then((_) {}, onError: (Object e) => finish(false, e));
      sub = response.stream.listen(
        (chunk) {
          sink.add(chunk);
          received += chunk.length;
          task.received = received;
          resetStall();
          if (DateTime.now().difference(started) > cap) {
            finish(false, _PrefetchException("total time cap exceeded"));
          }
        },
        onError: (Object e) => finish(false, e),
        onDone: () => finish(true),
        cancelOnError: true,
      );

      bool ok;
      try {
        ok = await completer.future;
      } finally {
        task.abort = null;
        await sink.flush();
        await sink.close();
      }

      if (task.canceled || !ok) return false;

      if (declaredTotal != null && received != declaredTotal) {
        throw _PrefetchException(
          "incomplete download $received/$declaredTotal",
        );
      }

      await partFile.rename(
        path.join(task.cacheDirectory, "$id-${task.transcodeTag}"),
      );
      return true;
    } finally {
      _currentDownloadSongId.add(null);
    }
  }

  Uri _streamUriFor(String id) {
    final con = _auth.con;
    final query = _subsonic.generateQuery({
      "id": [id],
      if (_format != null) "format": [_format!],
      if (_maxBitRate != null) "maxBitRate": [_maxBitRate!.toString()],
    }, con.auth);
    return Uri.parse(
      '${con.baseUri}/rest/stream${Uri(queryParameters: query)}',
    );
  }

  Future<bool> _isOffline() async {
    final result = await Connectivity().checkConnectivity();
    return result.isEmpty || result.contains(ConnectivityResult.none);
  }

  Future<void> _waitForConnectivity(_PrefetchTask task) async {
    if (!await _isOffline()) return;
    Log.trace("prefetch waiting for connectivity (${task.song.id})");
    final completer = Completer<void>();
    StreamSubscription? sub;
    void done() {
      sub?.cancel();
      if (!completer.isCompleted) completer.complete();
    }

    sub = Connectivity().onConnectivityChanged.listen((results) {
      if (results.isNotEmpty && !results.contains(ConnectivityResult.none)) {
        done();
      }
    });
    task.abort = done;
    await completer.future;
    task.abort = null;
  }

  Future<void> _delay(Duration d, _PrefetchTask task) async {
    final completer = Completer<void>();
    final timer = Timer(d, () {
      if (!completer.isCompleted) completer.complete();
    });
    task.abort = () {
      timer.cancel();
      if (!completer.isCompleted) completer.complete();
    };
    await completer.future;
    task.abort = null;
  }

  Duration _backoff(int attempt) {
    final seconds = min(60, 2 * pow(2, min(attempt, 5)).toInt());
    return Duration(seconds: seconds, milliseconds: _rand.nextInt(1000));
  }

  Duration _totalTimeCap(Duration? duration) {
    if (duration == null) return const Duration(minutes: 10);
    return duration * 4 + const Duration(seconds: 30);
  }

  int? _parseContentRangeTotal(String? header) {
    if (header == null) return null;
    final idx = header.lastIndexOf('/');
    if (idx < 0) return null;
    final total = header.substring(idx + 1).trim();
    if (total == "*") return null;
    return int.tryParse(total);
  }

  String _finalPath(String id, String tag) => path.join(_dir!, "$id-$tag");

  String _partPath(String id, String tag) => path.join(_dir!, "$id-$tag.part");

  Future<void> _deleteFile(String filePath) async {
    try {
      final f = File(filePath);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> _enforceCacheLimit() async {
    if (_dir == null) return;
    final directory = Directory(_dir!);
    if (!await directory.exists()) return;

    final files = <({File file, DateTime modified})>[];
    var totalBytes = 0;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      try {
        totalBytes += await entity.length();
        files.add((file: entity, modified: await entity.lastModified()));
      } catch (_) {}
    }

    final maxBytes = _settings.cacheSizeMb * 1024 * 1024;
    if (totalBytes <= maxBytes) return;

    files.sort((a, b) => a.modified.compareTo(b.modified));
    final protectedIds = <String>{
      if (_queue.current.value?.id != null) _queue.current.value!.id,
      ..._tasks.keys,
    };
    for (final entry in files) {
      if (totalBytes <= maxBytes) break;
      final file = entry.file;
      final name = path.basename(file.path);
      final cacheName =
          name.endsWith(".part") ? name.substring(0, name.length - 5) : name;
      final parsed = _parseCacheFileName(cacheName);
      if (parsed != null && protectedIds.contains(parsed.id)) continue;

      int size;
      try {
        size = await file.length();
        await file.delete();
      } catch (_) {
        continue;
      }
      totalBytes -= size;
      if (parsed != null) {
        final variants = _cachedVariants[parsed.id];
        variants?.remove(parsed.tag);
        if (_cached[parsed.id] == parsed.tag) {
          if (variants != null && variants.isNotEmpty) {
            _cached[parsed.id] = variants.contains(_currentProfileTag)
                ? _currentProfileTag
                : variants.first;
          } else {
            _cached.remove(parsed.id);
            _cachedVariants.remove(parsed.id);
          }
          _songRemovedFromCacheController.add(parsed.id);
        } else if (variants != null && variants.isEmpty) {
          _cachedVariants.remove(parsed.id);
        }
      }
      Log.trace("persistent cache evicted $name ($size bytes)");
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _reconcileDebounce?.cancel();
    _windowDebounce?.cancel();
    _queue.removeListener(_scheduleWindowUpdate);
    _settings.removeListener(_onSettingsChanged);
    _transcoding.removeListener(_updateTranscoding);
    _auth.removeListener(_onAuthChanged);
    _cancelAllTasks();
    _songCachedController.close();
    _songRemovedFromCacheController.close();
    _client.close();
    super.dispose();
  }
}
