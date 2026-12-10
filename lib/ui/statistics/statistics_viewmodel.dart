import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/opensubsonic/models/recap_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/server_stats_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/top_songs_recap_model.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';

class StatisticsViewModel extends ChangeNotifier {
  final SubsonicRepository _repository;

  int year = DateTime.now().year;
  bool loading = false;
  String? error;
  RecapModel? recap;
  TopSongsRecapModel? topSongs;
  ServerStatsModel? serverStats;

  StatisticsViewModel(this._repository);

  Future<void> load() async {
    loading = true;
    error = null;
    notifyListeners();

    final requestedYear = year;
    Log.debug("Loading listening statistics for $requestedYear");

    final recapResult = await _repository.getRecap(requestedYear);
    switch (recapResult) {
      case Ok<RecapModel>(:final value):
        recap = value;
        Log.debug(
          "Loaded recap for $requestedYear: "
          "durationMs=${value.totalDurationMs}, "
          "songs=${value.songCount}, albums=${value.albumCount}, "
          "artists=${value.artistCount}",
        );
      case Err<RecapModel>():
        error = "Could not load listening statistics.";
        Log.error(
          "Failed to load recap for $requestedYear",
          e: recapResult.error,
        );
    }

    final topSongsResult = await _repository.getTopSongsRecap(
      requestedYear,
    );
    switch (topSongsResult) {
      case Ok<TopSongsRecapModel>(:final value):
        topSongs = value;
        final topSongPreview = value.songs
            .take(5)
            .map(
              (song) =>
                  "${song.song.id}: ${song.totalDurationMs}ms / ${song.playCount} plays",
            )
            .join("; ");
        Log.debug(
          "Loaded top songs for $requestedYear: "
          "${value.songs.length} entries. Top entries: [$topSongPreview]",
        );
      case Err<TopSongsRecapModel>():
        topSongs = null;
        Log.error(
          "Failed to load top songs for $requestedYear",
          e: topSongsResult.error,
        );
    }

    // A 403 response means the current account is not a server administrator.
    // Other errors also keep server-only data hidden.
    final serverResult = await _repository.getServerStats();
    switch (serverResult) {
      case Ok<ServerStatsModel>(:final value):
        serverStats = value;
        Log.debug(
          "Loaded server statistics: version=${value.version}, "
          "songs=${value.songCount}, users=${value.userCount}",
        );
      case Err<ServerStatsModel>():
        serverStats = null;
        // Non-admin accounts are expected to receive 403 here.
        Log.debug("Server statistics are unavailable: ${serverResult.error}");
    }

    loading = false;
    notifyListeners();
  }

  Future<void> changeYear(int delta) async {
    final nextYear = year + delta;
    if (nextYear > DateTime.now().year || nextYear < 2000) return;
    year = nextYear;
    await load();
  }
}
