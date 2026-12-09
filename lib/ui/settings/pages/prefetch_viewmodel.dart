/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/settings/prefetch.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:material_ui/material_ui.dart';

class PrefetchViewModel extends ChangeNotifier {
  final SettingsRepository _settings;

  bool _enabled;

  bool get enabled => _enabled;

  int _count;

  int get count => _count;

  int _cacheSizeMb;

  int get cacheSizeMb => _cacheSizeMb;

  int get minCacheSizeMb => PrefetchSettings.cacheSizeMbMin;

  int get maxCacheSizeMb => PrefetchSettings.cacheSizeMbMax;

  int get minCount => PrefetchSettings.countMin;

  PrefetchViewModel({required SettingsRepository settings})
    : _settings = settings,
      _enabled = settings.prefetch.enabled,
      _count = settings.prefetch.count,
      _cacheSizeMb = settings.prefetch.cacheSizeMb {
    _settings.prefetch.addListener(_onSettingsChanged);

    // Repair the legacy value if the cache-size default was copied into the
    // track-count setting before the settings migration ran.
    // The cache-size default was accidentally written to the track-count
    // preference in an earlier UI regression. Repair it independently of the
    // current cache-size value so users who changed the cache limit are fixed
    // as well.
    if (_count == PrefetchSettings.cacheSizeMbDefault) {
      _settings.prefetch.count = PrefetchSettings.countDefault;
    }
  }

  set enabled(bool value) {
    if (value) {
      _settings.prefetch.enabled = true;
    } else {
      _settings.prefetch.reset();
    }
  }

  set count(int value) {
    _settings.prefetch.count = value;
  }

  set cacheSizeMb(int value) {
    _settings.prefetch.cacheSizeMb = value;
  }

  void _onSettingsChanged() {
    _enabled = _settings.prefetch.enabled;
    _count = _settings.prefetch.count;
    _cacheSizeMb = _settings.prefetch.cacheSizeMb;
    notifyListeners();
  }

  @override
  void dispose() {
    _settings.prefetch.removeListener(_onSettingsChanged);
    super.dispose();
  }
}
