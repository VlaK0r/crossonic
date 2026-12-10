class RecapModel {
  final int totalDurationMs;
  final int songCount;
  final int albumCount;
  final int artistCount;

  const RecapModel({
    required this.totalDurationMs,
    required this.songCount,
    required this.albumCount,
    required this.artistCount,
  });

  factory RecapModel.fromJson(Map<String, dynamic> json) => RecapModel(
    totalDurationMs: (json["totalDurationMs"] as num).toInt(),
    songCount: (json["songCount"] as num).toInt(),
    albumCount: (json["albumCount"] as num).toInt(),
    artistCount: (json["artistCount"] as num).toInt(),
  );
}
