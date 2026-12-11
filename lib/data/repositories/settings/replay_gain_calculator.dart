import 'dart:math';

import 'package:crossonic/data/repositories/settings/replay_gain.dart';

/// Resolves ReplayGain to the linear multiplier expected by the audio players.
///
/// The Auto mode keeps the existing behavior: album gain is used only when
/// the current track is surrounded by tracks from the same album (queue edges
/// count as matching boundaries).
class ReplayGainCalculator {
  const ReplayGainCalculator._();

  static double multiplier({
    required ReplayGainMode mode,
    required double fallbackGain,
    required bool preferServerFallbackGain,
    required String? albumId,
    required String? previousAlbumId,
    required String? nextAlbumId,
    required double? trackGain,
    required double? albumGain,
    required double? serverFallbackGain,
    required int queueLength,
  }) {
    if (mode == ReplayGainMode.disabled) return 1;

    var effectiveMode = mode;
    if (effectiveMode == ReplayGainMode.auto) {
      effectiveMode = ReplayGainMode.track;
      if (albumId != null) {
        final previousIsSameAlbum =
            previousAlbumId == null || previousAlbumId == albumId;
        final nextIsSameAlbum =
            nextAlbumId == null || nextAlbumId == albumId;
        if (previousIsSameAlbum && nextIsSameAlbum && queueLength > 1) {
          effectiveMode = ReplayGainMode.album;
        }
      }
    }

    var gain = fallbackGain;
    if (trackGain != null &&
        (effectiveMode == ReplayGainMode.track || albumGain == null)) {
      gain = trackGain;
    } else if (albumGain != null) {
      gain = albumGain;
    } else if (preferServerFallbackGain) {
      gain = serverFallbackGain ?? gain;
    }

    return pow(10, gain / 20).toDouble();
  }
}
