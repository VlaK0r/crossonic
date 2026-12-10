import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/opensubsonic/models/recap_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/server_stats_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/top_songs_recap_model.dart';
import 'package:flutter/foundation.dart';

class StatisticsViewModel extends ChangeNotifier {
  final SubsonicRepository _repository;

  int year = DateTime.now().year;
  bool loading = false;
  String? error;
  RecapModel? recap;
  TopSongsRecapModel? topSongs;
  ServerStatsModel? serverStats;

  StatisticsViewModel({required SubsonicRepository repository})
      : _repository = repository;

  Future<void> load() async {
    loading = true;
    error = null;
    notifyListeners();

    final recapResult = await _repository.getRecap(year);
    switch (recapResult) {
      case Ok<RecapModel>(:final value):
        recap = value;
      case Err<RecapModel>():
        error = "Could not load listening statistics.";
    }

    final topSongsResult = await _repository.getTopSongsRecap(year);
    switch (topSongsResult) {
      case Ok<TopSongsRecapModel>(:final value):
        topSongs = value;
      case Err<TopSongsRecapModel>():
        topSongs = null;
    }

    // A 403 response means the current account is not a server administrator.
    // Other errors also keep server-only data hidden.
    final serverResult = await _repository.getServerStats();
    switch (serverResult) {
      case Ok<ServerStatsModel>(:final value):
        serverStats = value;
      case Err<ServerStatsModel>():
        serverStats = null;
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
