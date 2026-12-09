/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:math';

import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:flutter/foundation.dart';

class PrefetchSettings extends ChangeNotifier {
  static const String _enabledKey = "prefetch.enabled";
  static const String _countKey = "prefetch.count";
  static const String _cacheSizeKey = "prefetch.cache_size_mb";

  static const int countMin = 2;
  static const int _countDefault = 5;
  static const int cacheSizeMbDefault = 2048;
  static const int cacheSizeMbMin = 64;
  static const int cacheSizeMbMax = 16384;

  final KeyValueRepository _repo;

  bool _enabled = false;

  bool get enabled => _enabled;

  int _count = _countDefault;

  int get count => _count;

  int _cacheSizeMb = cacheSizeMbDefault;

  int get cacheSizeMb => _cacheSizeMb;

  PrefetchSettings({required KeyValueRepository keyValueRepository})
    : _repo = keyValueRepository;

  Future<void> load() async {
    Log.trace("loading prefetch settings");
    _enabled = await _repo.loadBool(_enabledKey) ?? false;

    final storedCount = await _repo.loadInt(_countKey);
    if (storedCount == cacheSizeMbDefault) {
      // A previous settings UI regression could store the cache-size default
      // in the track-count preference. Repair that known invalid value.
      _count = _countDefault;
      await _repo.store(_countKey, _countDefault);
      Log.info(
        "corrected invalid prefetch track count from $storedCount "
        "to $_countDefault",
      );
    } else {
      _count = max(countMin, storedCount ?? _countDefault);
    }

    _cacheSizeMb = (await _repo.loadInt(_cacheSizeKey) ?? cacheSizeMbDefault)
        .clamp(cacheSizeMbMin, cacheSizeMbMax)
        .toInt();
    notifyListeners();
  }

  set enabled(bool enabled) {
    if (_enabled == enabled) return;
    Log.debug("prefetch enabled setting: $enabled");
    _enabled = enabled;
    notifyListeners();
    _repo.store(_enabledKey, enabled);
  }

  set count(int count) {
    count = max(countMin, count);
    if (_count == count) return;
    Log.debug("prefetch count setting: $count");
    _count = count;
    notifyListeners();
    _repo.store(_countKey, count);
  }

  set cacheSizeMb(int value) {
    value = value.clamp(cacheSizeMbMin, cacheSizeMbMax).toInt();
    if (_cacheSizeMb == value) return;
    Log.debug("prefetch cache size: $value MB");
    _cacheSizeMb = value;
    notifyListeners();
    _repo.store(_cacheSizeKey, value);
  }

  void reset() {
    Log.debug("resetting prefetching settings");
    _count = _countDefault;
    _cacheSizeMb = cacheSizeMbDefault;
    _enabled = false;
    notifyListeners();
    _repo.remove(_enabledKey);
    _repo.remove(_countKey);
    _repo.remove(_cacheSizeKey);
  }
}
