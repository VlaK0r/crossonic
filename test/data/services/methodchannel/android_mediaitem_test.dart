import 'package:crossonic/data/services/methodchannel/android_mediaitem.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('serializes the per-track ReplayGain multiplier', () {
    final message = AndroidMediaItem(
      id: 'song-1',
      browsable: false,
      playable: true,
      replayGain: 0.70794578,
    ).toMsgData();

    expect(message['replayGain'], closeTo(0.70794578, 0.000001));
  });

  test('omits ReplayGain when no per-track value is provided', () {
    final message = AndroidMediaItem(
      id: 'song-1',
      browsable: false,
      playable: true,
    ).toMsgData();

    expect(message.containsKey('replayGain'), isFalse);
  });
}
