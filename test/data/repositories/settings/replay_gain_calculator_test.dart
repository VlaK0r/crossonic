import 'package:crossonic/data/repositories/settings/replay_gain.dart';
import 'package:crossonic/data/repositories/settings/replay_gain_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const calculator = ReplayGainCalculator._;

  double calculate({
    ReplayGainMode mode = ReplayGainMode.track,
    double fallbackGain = -8,
    bool preferServerFallbackGain = true,
    String? albumId = 'album-a',
    String? previousAlbumId,
    String? nextAlbumId,
    double? trackGain = -3,
    double? albumGain = -7,
    double? serverFallbackGain = -5,
    int queueLength = 10,
  }) {
    return ReplayGainCalculator.multiplier(
      mode: mode,
      fallbackGain: fallbackGain,
      preferServerFallbackGain: preferServerFallbackGain,
      albumId: albumId,
      previousAlbumId: previousAlbumId,
      nextAlbumId: nextAlbumId,
      trackGain: trackGain,
      albumGain: albumGain,
      serverFallbackGain: serverFallbackGain,
      queueLength: queueLength,
    );
  }

  test('track mode uses track gain', () {
    expect(calculate(), closeTo(0.70794578, 0.000001));
  });

  test('album mode uses album gain', () {
    expect(
      calculate(mode: ReplayGainMode.album),
      closeTo(0.44668359, 0.000001),
    );
  });

  test('auto mode uses album gain within a continuous album run', () {
    expect(
      calculate(
        mode: ReplayGainMode.auto,
        previousAlbumId: 'album-a',
        nextAlbumId: 'album-a',
      ),
      closeTo(0.44668359, 0.000001),
    );
  });

  test('auto mode uses track gain at an album boundary', () {
    expect(
      calculate(
        mode: ReplayGainMode.auto,
        previousAlbumId: 'album-a',
        nextAlbumId: 'album-b',
      ),
      closeTo(0.70794578, 0.000001),
    );
  });

  test('auto mode treats queue edges as matching album boundaries', () {
    expect(
      calculate(
        mode: ReplayGainMode.auto,
        previousAlbumId: null,
        nextAlbumId: 'album-a',
      ),
      closeTo(0.44668359, 0.000001),
    );
  });

  test('auto mode falls back to track gain for a one-track queue', () {
    expect(
      calculate(
        mode: ReplayGainMode.auto,
        previousAlbumId: null,
        nextAlbumId: null,
        queueLength: 1,
      ),
      closeTo(0.70794578, 0.000001),
    );
  });

  test('server fallback is preferred when track and album gains are absent',
      () {
    expect(
      calculate(
        trackGain: null,
        albumGain: null,
        serverFallbackGain: -5,
      ),
      closeTo(0.56234133, 0.000001),
    );
  });

  test('local fallback is used when server fallback is not preferred', () {
    expect(
      calculate(
        trackGain: null,
        albumGain: null,
        preferServerFallbackGain: false,
        fallbackGain: -9,
      ),
      closeTo(0.35481339, 0.000001),
    );
  });

  test('disabled mode returns unity gain', () {
    expect(calculate(mode: ReplayGainMode.disabled), 1);
  });

  test('album mode falls back to track gain when album gain is missing', () {
    expect(
      calculate(mode: ReplayGainMode.album, albumGain: null),
      closeTo(0.70794578, 0.000001),
    );
  });
}
