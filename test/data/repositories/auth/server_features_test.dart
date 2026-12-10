import 'package:crossonic/data/repositories/auth/models/server_features.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('restores the playbackReport OpenSubsonic extension', () {
    final features = ServerFeatures.fromJson({
      'isCrossonic': true,
      'formPost': [1],
      'playbackReport': [1],
    });

    expect(features.isCrossonic, isTrue);
    expect(features.formPost, {1});
    expect(features.playbackReport, {1});
  });

  test('keeps playbackReport when copying cached server features', () {
    final features = ServerFeatures(
      isCrossonic: true,
      formPost: {1},
      playbackReport: {1},
    );

    final updated = features.copyWith(crossonicVersion: null);

    expect(updated.playbackReport, {1});
  });
}
