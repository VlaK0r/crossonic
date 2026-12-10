class ServerStatsModel {
  final String version;
  final DateTime startedAt;
  final int uptimeSeconds;
  final int songCount;
  final int userCount;
  final bool scanning;
  final int scannedCount;
  final bool fullScan;
  final DateTime? scanStartedAt;
  final DateTime? lastScan;
  final int goroutineCount;
  final int heapAllocBytes;
  final int memorySysBytes;

  const ServerStatsModel({
    required this.version,
    required this.startedAt,
    required this.uptimeSeconds,
    required this.songCount,
    required this.userCount,
    required this.scanning,
    required this.scannedCount,
    required this.fullScan,
    required this.scanStartedAt,
    required this.lastScan,
    required this.goroutineCount,
    required this.heapAllocBytes,
    required this.memorySysBytes,
  });

  factory ServerStatsModel.fromJson(Map<String, dynamic> json) =>
      ServerStatsModel(
        version: json["version"] as String,
        startedAt: DateTime.parse(json["startedAt"] as String),
        uptimeSeconds: (json["uptimeSeconds"] as num).toInt(),
        songCount: (json["songCount"] as num).toInt(),
        userCount: (json["userCount"] as num).toInt(),
        scanning: json["scanning"] as bool,
        scannedCount: (json["scannedCount"] as num).toInt(),
        fullScan: json["fullScan"] as bool,
        scanStartedAt: json["scanStartedAt"] == null
            ? null
            : DateTime.parse(json["scanStartedAt"] as String),
        lastScan: json["lastScan"] == null
            ? null
            : DateTime.parse(json["lastScan"] as String),
        goroutineCount: (json["goroutineCount"] as num).toInt(),
        heapAllocBytes: (json["heapAllocBytes"] as num).toInt(),
        memorySysBytes: (json["memorySysBytes"] as num).toInt(),
      );
}
