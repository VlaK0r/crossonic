import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/opensubsonic/models/server_stats_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/top_songs_recap_model.dart';
import 'package:crossonic/ui/statistics/statistics_viewmodel.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

@RoutePage()
class StatisticsPage extends StatefulWidget {
  const StatisticsPage({super.key});

  @override
  State<StatisticsPage> createState() => _StatisticsPageState();
}

class _StatisticsPageState extends State<StatisticsPage> {
  late final StatisticsViewModel _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = StatisticsViewModel(context.read<SubsonicRepository>());
    _viewModel.load();
  }

  @override
  void dispose() {
    _viewModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      child: ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          if (_viewModel.loading && _viewModel.recap == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (_viewModel.error != null && _viewModel.recap == null) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_viewModel.error!),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: _viewModel.load,
                    child: const Text("Retry"),
                  ),
                ],
              ),
            );
          }

          final recap = _viewModel.recap;
          return RefreshIndicator(
            onRefresh: _viewModel.load,
            child: ListView(
              padding: const EdgeInsets.all(16),
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: "Previous year",
                    onPressed: _viewModel.loading
                        ? null
                        : () => _viewModel.changeYear(-1),
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text(
                    "${_viewModel.year}",
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  IconButton(
                    tooltip: "Next year",
                    onPressed: _viewModel.loading ||
                            _viewModel.year >= DateTime.now().year
                        ? null
                        : () => _viewModel.changeYear(1),
                    icon: const Icon(Icons.chevron_right),
                  ),
                  IconButton(
                    tooltip: "Refresh statistics",
                    onPressed: _viewModel.loading ? null : _viewModel.load,
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
              if (recap != null) ...[
                LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = constraints.maxWidth >= 700 ? 4 : 2;
                    final width =
                        (constraints.maxWidth - 12 * (columns - 1)) / columns;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        _MetricCard(
                          width: width,
                          label: "Listening time",
                          value: _formatDuration(recap.totalDurationMs),
                          icon: Icons.headphones,
                        ),
                        _MetricCard(
                          width: width,
                          label: "Unique tracks",
                          value: recap.songCount.toString(),
                          icon: Icons.music_note,
                        ),
                        _MetricCard(
                          width: width,
                          label: "Albums",
                          value: recap.albumCount.toString(),
                          icon: Icons.album,
                        ),
                        _MetricCard(
                          width: width,
                          label: "Artists",
                          value: recap.artistCount.toString(),
                          icon: Icons.person,
                        ),
                      ],
                    );
                  },
                ),
              ],
              const SizedBox(height: 24),
              Text("Most listened tracks",
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              _TopSongs(songs: _viewModel.topSongs?.songs ?? const []),
              if (_viewModel.serverStats != null) ...[
                const SizedBox(height: 28),
                Text("Server",
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                _ServerStats(stats: _viewModel.serverStats!),
              ],
              if (_viewModel.loading)
                const Padding(
                  padding: EdgeInsets.only(top: 16),
                  child: LinearProgressIndicator(),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  final double width;
  final String label;
  final String value;
  final IconData icon;

  const _MetricCard({
    required this.width,
    required this.label,
    required this.value,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 12),
              Text(value, style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 4),
              Text(label, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopSongs extends StatelessWidget {
  final List<TopSongRecapModel> songs;

  const _TopSongs({required this.songs});

  @override
  Widget build(BuildContext context) {
    if (songs.isEmpty) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text("No listening history for this year yet."),
        ),
      );
    }
    return Card(
      child: Column(
        children: [
          for (var i = 0; i < songs.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            ListTile(
              leading: CircleAvatar(child: Text("${i + 1}")),
              title: Text(songs[i].song.title,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                [
                  if (songs[i].song.artist?.isNotEmpty == true)
                    songs[i].song.artist!,
                  if (songs[i].song.album?.isNotEmpty == true)
                    songs[i].song.album!,
                ].join(" • "),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(_formatDuration(songs[i].totalDurationMs)),
                  if (songs[i].playCount != null)
                    Text(
                      "${songs[i].playCount} plays",
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ServerStats extends StatelessWidget {
  final ServerStatsModel stats;

  const _ServerStats({required this.stats});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(
        children: [
          _statTile("Version", stats.version),
          _statTile("Uptime", _formatUptime(stats.uptimeSeconds)),
          _statTile("Songs", stats.songCount.toString()),
          _statTile("Users", stats.userCount.toString()),
          _statTile(
            "Library scan",
            stats.scanning
                ? "${stats.fullScan ? "Full scan" : "Incremental scan"} · ${stats.scannedCount} files"
                : "Idle",
          ),
          _statTile(
            "Last scan",
            stats.lastScan == null ? "Not available" : _formatDate(stats.lastScan!),
          ),
        ],
      ),
    );
  }

  Widget _statTile(String label, String value) => ListTile(
        dense: true,
        title: Text(label),
        trailing: Text(value, textAlign: TextAlign.end),
      );
}

String _formatDuration(int milliseconds) {
  final duration = Duration(milliseconds: milliseconds);
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  if (milliseconds <= 0) return "Not recorded";
  if (hours == 0 && minutes == 0) return "${duration.inSeconds} s";
  if (hours == 0) return "$minutes min";
  return minutes == 0 ? "$hours h" : "$hours h $minutes min";
}

String _formatUptime(int seconds) {
  final duration = Duration(seconds: seconds);
  final days = duration.inDays;
  final hours = duration.inHours.remainder(24);
  final minutes = duration.inMinutes.remainder(60);
  if (days > 0) return "$days d $hours h";
  if (hours > 0) return "$hours h $minutes min";
  return "$minutes min";
}

String _formatDate(DateTime date) {
  final local = date.toLocal();
  final d = local.day.toString().padLeft(2, "0");
  final m = local.month.toString().padLeft(2, "0");
  return "$d.$m.${local.year}";
}
