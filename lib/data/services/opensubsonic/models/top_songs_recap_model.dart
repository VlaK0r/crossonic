import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';

class TopSongsRecapModel {
  final List<TopSongRecapModel> songs;

  const TopSongsRecapModel({required this.songs});

  factory TopSongsRecapModel.fromJson(Map<String, dynamic> json) =>
      TopSongsRecapModel(
        songs: ((json["song"] as List<dynamic>?) ?? const [])
            .map((song) => TopSongRecapModel.fromJson(
                  Map<String, dynamic>.from(song as Map),
                ))
            .toList(),
      );
}

class TopSongRecapModel {
  final ChildModel song;
  final int totalDurationMs;
  final int playCount;

  const TopSongRecapModel({
    required this.song,
    required this.totalDurationMs,
    required this.playCount,
  });

  factory TopSongRecapModel.fromJson(Map<String, dynamic> json) =>
      TopSongRecapModel(
        song: ChildModel.fromJson(json),
        totalDurationMs: (json["totalDurationMs"] as num).toInt(),
        playCount: (json["playCount"] as num?)?.toInt() ?? 0,
      );
}
