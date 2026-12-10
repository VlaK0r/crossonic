/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart';

class _Scrobble {
  final String songId;
  final DateTime time;
  Duration listenDuration;
  final Duration? songDuration;
  bool reportedToServer = false;

  _Scrobble({
    required this.songId,
    required this.time,
    required this.listenDuration,
    required this.songDuration,
  });
}

class Scrobbler {
  static const scrobbleCacheKey = "scrobble-cache";

  final SubsonicService _subsonic;
  final Database _db;
  final AuthRepository _auth;
  final PlaybackManager _playbackManager;

  _Scrobble? _current;
  bool _submitting = false;
  bool _submitAgain = false;
  bool _playing = false;
  bool _finishingCurrent = false;
  bool _timerUpdateInProgress = false;
  DateTime? _playingSince;

  Timer? _storeCurrentTimer;
  StreamSubscription<
    ({Song? current, Song? next, bool currentChanged, bool fromAdvance})
  >? _currentSubscription;
  StreamSubscription<PlaybackStatus>? _playbackSubscription;
  Future<void> _eventQueue = Future<void>.value();

  Scrobbler.enable({
    required PlaybackManager playbackManager,
    required Database database,
    required AuthRepository authRepository,
    required SubsonicService subsonicService,
  }) : _db = database,
       _subsonic = subsonicService,
       _auth = authRepository,
       _playbackManager = playbackManager {
    _auth.addListener(_onAuthChanged);
    _currentSubscription = playbackManager.queue.currentAndNext.listen((
      event,
    ) {
      if (event.currentChanged) {
        _enqueue(
          () => _onCurrentChanged(
            event.current,
            fromAdvance: event.fromAdvance,
          ),
        );
      }
    });
    _playbackSubscription = playbackManager.player.playbackStatus.listen(
      (status) => _enqueue(() => _onPlaybackStatusChanged(status)),
    );
  }

  bool get _supportsPlaybackReport =>
      _auth.serverFeatures.value.playbackReport.contains(1) &&
      _auth.serverFeatures.value.formPost.contains(1);

  bool get _includeListenDuration =>
      _auth.serverFeatures.value.isCrossonic ||
      _auth.serverFeatures.value.playbackReport.contains(1);

  void _enqueue(Future<void> Function() action) {
    _eventQueue = _eventQueue.then((_) async {
      try {
        await action();
      } catch (e, st) {
        Log.error("Scrobbler event failed", e: e, st: st);
      }
    });
  }

  Future<void> _onCurrentChanged(
    Song? song, {
    required bool fromAdvance,
  }) async {
    Log.trace("song change detected: ${song?.title} (${song?.id})");

    // QueueManager explicitly marks natural player advances. Manual selection
    // or a remote queue replacement waits for the actual playing event below.
    final continuePlaying = song != null && fromAdvance;
    await _finishCurrent(continuePlaying: continuePlaying);
    await _submitScrobbles();

    // Selecting or loading a track while stopped/paused is not a listen.
    // The session timestamp is created on the actual playing transition.
    if (song != null && continuePlaying) {
      await _startCurrent(song);
    }
  }

  Future<void> _startCurrent(Song song) async {
    final current = _Scrobble(
      songId: song.id,
      time: DateTime.now(),
      listenDuration: Duration.zero,
      songDuration: song.duration,
    );
    _current = current;
    _playingSince = _playing ? DateTime.now() : null;
    await _storeCurrent();

    if (!_auth.isAuthenticated) return;

    if (_supportsPlaybackReport && _playing) {
      await _reportPlayback(current, PlaybackReportState.starting, Duration.zero);
      await _reportPlayback(
        current,
        PlaybackReportState.playing,
        _playbackManager.player.position,
      );
      // The standard Subsonic now-playing scrobble updates legacy server
      // clients and forwards the temporary ListenBrainz playing_now event.
      await _submitLegacyNowPlaying(current);
    } else if (!_supportsPlaybackReport && _playing) {
      await _submitLegacyNowPlaying(current);
    }
  }

  Future<void> _onPlaybackStatusChanged(PlaybackStatus status) async {
    switch (status) {
      case PlaybackStatus.playing:
        await _setPlaying(true);
        if (_current == null) {
          // A synchronized queue may keep its current item after Stop. Starting
          // playback again must create a fresh session for that same item.
          final song = _playbackManager.queue.current.value;
          if (song != null) {
            await _startCurrent(song);
          }
          return;
        }
        final current = _current!;
        if (_supportsPlaybackReport) {
          if (!current.reportedToServer) {
            await _reportPlayback(
              current,
              PlaybackReportState.starting,
              _playbackManager.player.position,
            );
          }
          await _reportPlayback(
            current,
            PlaybackReportState.playing,
            _playbackManager.player.position,
          );
          // Keep the standard scrobble(submission=false) path for
          // ListenBrainz Now Playing; playbackReport itself is state-only.
          await _submitLegacyNowPlaying(current);
        } else {
          await _submitLegacyNowPlaying(current);
        }
        return;
      case PlaybackStatus.paused:
        await _setPlaying(false);
        final current = _current;
        if (current != null &&
            _supportsPlaybackReport &&
            current.reportedToServer) {
          await _reportPlayback(
            current,
            PlaybackReportState.paused,
            _playbackManager.player.position,
          );
        }
        return;
      case PlaybackStatus.stopped:
        await _finishCurrent();
        await _submitScrobbles();
        return;
      case PlaybackStatus.loading:
        // Loading is not a pause or stop, but the old item is no longer
        // playing. The current-item event will close its session separately.
        await _setPlaying(false);
        return;
    }
  }

  Future<void> _setPlaying(bool playing) async {
    if (_playing == playing) return;

    _playing = playing;
    if (_current == null) {
      _playingSince = null;
    } else {
      await _updateCurrent();
    }

    if (_playing) {
      _storeCurrentTimer ??= Timer.periodic(
        const Duration(seconds: 10),
        (_) async {
          if (_current == null || _timerUpdateInProgress) return;
          _timerUpdateInProgress = true;
          try {
            await _updateCurrent();
          } finally {
            _timerUpdateInProgress = false;
          }
        },
      );
    } else {
      _storeCurrentTimer?.cancel();
      _storeCurrentTimer = null;
    }
  }

  Future<void> _finishCurrent({bool continuePlaying = false}) async {
    final current = _current;
    if (_finishingCurrent) return;
    if (current == null) {
      // Playback can enter stopped/loading before the first track event has
      // created a session. Still keep the local timer/state consistent.
      _playing = continuePlaying;
      _playingSince = null;
      if (!continuePlaying) {
        _storeCurrentTimer?.cancel();
        _storeCurrentTimer = null;
      }
      return;
    }

    _finishingCurrent = true;
    try {
      // Persist the final active interval before moving the row to the pending
      // submission queue.
      await _updateCurrent();
      _current = null;

      if (continuePlaying) {
        _playing = true;
        _playingSince = DateTime.now();
      } else {
        _playing = false;
        _playingSince = null;
        _storeCurrentTimer?.cancel();
        _storeCurrentTimer = null;
      }

      if (_supportsPlaybackReport && _auth.isAuthenticated) {
        await _reportPlayback(
          current,
          PlaybackReportState.stopped,
          _playbackManager.player.position,
        );
      }
    } finally {
      _finishingCurrent = false;
    }
  }

  Future<void> _submitLegacyNowPlaying(_Scrobble scrobble) async {
    if (!_auth.isAuthenticated) return;
    final result = await _subsonic.scrobble(
      _auth.con,
      [
        (
          songId: scrobble.songId,
          time: scrobble.time,
          listenDuration: scrobble.listenDuration,
        ),
      ],
      false,
      false,
    );
    if (result is Err) {
      Log.warn("Failed to upload now playing", e: result.error);
    }
  }

  Future<bool> _reportPlayback(
    _Scrobble scrobble,
    PlaybackReportState state,
    Duration position,
  ) async {
    if (!_auth.isAuthenticated || !_supportsPlaybackReport) return false;
    final result = await _subsonic.reportPlayback(
      _auth.con,
      mediaId: scrobble.songId,
      positionMs: position.inMilliseconds < 0 ? 0 : position.inMilliseconds,
      state: state,
      playbackRate: 1,
      // Permanent history is submitted below through the standard scrobble
      // endpoint; reportPlayback is used for state/Now Playing only.
      ignoreScrobble: true,
    );
    if (result is Err) {
      Log.warn(
        "Failed to report playback state ${state.name}",
        e: result.error,
      );
      return false;
    }
    scrobble.reportedToServer = true;
    return true;
  }

  Future<void> _storeCurrent() async {
    final current = _current;
    if (current == null) return;

    await _db.managers.scrobbleTable.create(
      (o) => o(
        songId: current.songId,
        startTime: current.time,
        listenDurationMs: current.listenDuration.inMilliseconds,
        songDurationMs: Value(current.songDuration?.inMilliseconds),
      ),
      mode: InsertMode.replace,
    );
  }

  Future<void> _updateCurrent() async {
    final current = _current;
    if (current == null) return;

    if (_playingSince != null) {
      final difference = DateTime.now().difference(_playingSince!);
      if (!difference.isNegative) {
        current.listenDuration += difference;
      }
    }
    _playingSince = _playing ? DateTime.now() : null;

    Log.trace(
      "Storing current state in db: songId: ${current.songId}, startTime: ${current.time}, ${current.listenDuration}, songDuration: ${current.songDuration}",
    );
    await _storeCurrent();
  }

  bool _isEligibleForSubmission(int listenDurationMs, int? songDurationMs) {
    if (_auth.serverFeatures.value.isCrossonic) {
      return listenDurationMs >= 1000;
    }
    return (songDurationMs != null && listenDurationMs >= 10000) ||
        listenDurationMs >= const Duration(minutes: 4).inMilliseconds ||
        (songDurationMs != null && listenDurationMs >= songDurationMs / 2);
  }

  Future<void> _deleteScrobble(String songId, DateTime startTime) async {
    await _db.managers.scrobbleTable
        .filter((f) => f.songId(songId) & f.startTime(startTime))
        .delete();
  }

  Future<void> _submitScrobbles() async {
    if (!_auth.isAuthenticated) return;
    if (_submitting) {
      _submitAgain = true;
      return;
    }

    _submitting = true;
    try {
      do {
        _submitAgain = false;
        final pending = await _db.managers.scrobbleTable
            .filter(
              (f) => (f.songId(_current?.songId) & f.startTime(_current?.time))
                  .not(),
            )
            .get();
        if (pending.isEmpty) return;

        final eligible = pending
            .where(
              (s) => _isEligibleForSubmission(
                s.listenDurationMs,
                s.songDurationMs,
              ),
            )
            .toList();

        // Short listens that do not meet the target server's normal scrobble
        // threshold are deliberately discarded, matching Subsonic behaviour.
        final eligibleKeys = eligible
            .map((s) => (s.songId, s.startTime))
            .toSet();
        for (final scrobble in pending) {
          if (!eligibleKeys.contains((scrobble.songId, scrobble.startTime))) {
            await _deleteScrobble(scrobble.songId, scrobble.startTime);
          }
        }
        if (eligible.isEmpty) return;

        Log.debug("submitting unsubmitted scrobbles: ${eligible.length}");
        final batchResult = await _subsonic.scrobble(
          _auth.con,
          eligible.map(
            (s) => (
              songId: s.songId,
              time: s.startTime,
              listenDuration: Duration(milliseconds: s.listenDurationMs),
            ),
          ),
          true,
          // Send the Crossonic duration extension only to servers that
          // advertise Crossonic support (or playbackReport v1).
          _includeListenDuration,
        );

        if (batchResult is Ok) {
          for (final scrobble in eligible) {
            await _deleteScrobble(scrobble.songId, scrobble.startTime);
          }
          continue;
        }

        final batchError = (batchResult as Err).error;
        if (batchError is ConnectionException) {
          // Keep the entire batch so it can be retried after reconnecting.
          return;
        }

        // If a server rejects a batch, retry each item. Remove only items the
        // server explicitly acknowledged; never drop failed rows because one
        // neighbouring item succeeded.
        for (final scrobble in eligible) {
          final result = await _subsonic.scrobble(
            _auth.con,
            [
              (
                songId: scrobble.songId,
                time: scrobble.startTime,
                listenDuration: Duration(milliseconds: scrobble.listenDurationMs),
              ),
            ],
            true,
            _includeListenDuration,
          );
          if (result is Ok) {
            await _deleteScrobble(scrobble.songId, scrobble.startTime);
          } else {
            Log.error(
              "Failed to upload scrobble: $scrobble",
              e: (result as Err).error,
            );
          }
        }
        return;
      } while (_submitAgain);
    } finally {
      _submitting = false;
      if (_submitAgain) {
        _submitAgain = false;
        unawaited(_submitScrobbles());
      }
    }
  }

  void _onAuthChanged() {
    _enqueue(() async {
      if (_auth.isAuthenticated) {
        Log.trace("authenticated, trying to submit scrobbles");
        await _submitScrobbles();
        final song = _playbackManager.queue.current.value;
        final currentlyPlaying =
            _playbackManager.player.playbackStatus.value ==
            PlaybackStatus.playing;
        _playing = currentlyPlaying;
        if (_current == null && song != null && currentlyPlaying) {
          await _startCurrent(song);
        } else if (_current != null && _supportsPlaybackReport) {
          // Re-establish transient server state after reconnect/restart.
          await _reportPlayback(
            _current!,
            PlaybackReportState.starting,
            _playbackManager.player.position,
          );
          await _reportPlayback(
            _current!,
            currentlyPlaying
                ? PlaybackReportState.playing
                : PlaybackReportState.paused,
            _playbackManager.player.position,
          );
          if (currentlyPlaying) {
            await _submitLegacyNowPlaying(_current!);
          }
        } else if (_current != null && currentlyPlaying) {
          await _submitLegacyNowPlaying(_current!);
        }
        return;
      }

      Log.trace("unauthenticated, retaining only local playback state");
      // AuthRepository clears the local database on logout. The current media
      // can remain loaded, but no authenticated scrobble session remains.
      _current = null;
      _playing = false;
      _playingSince = null;
      _storeCurrentTimer?.cancel();
      _storeCurrentTimer = null;
    });
  }

  void dispose() {
    _storeCurrentTimer?.cancel();
    _currentSubscription?.cancel();
    _playbackSubscription?.cancel();
    _auth.removeListener(_onAuthChanged);
  }
}
