/// NeoSlot's save sync through Syncthing, in place of NeoSync.
///
/// Syncthing (a separate app) keeps one folder the same on every device the
/// player links. NeoSlot keeps each game's saves and states mirrored in that
/// folder, laid out as RetroArch lays them out (`saves/…`, `states/…`):
/// before a game starts the folder's newer copies come in, after it closes
/// the changed saves go out, and Sync Now does both for every save. When a
/// save changed on both sides, the newer one wins and the other is kept under
/// `kept/` in the folder ([decideSyncthing]). No account, no server.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/game_model.dart';
import '../../models/neo_sync_models.dart';
import '../../providers/neo_sync_provider.dart';
import '../../services/logger_service.dart';
import '../../utils/rom_stem.dart';
import '../../utils/safe_path.dart';
import '../i_sync_provider.dart';
import '../syncthing/syncthing_decision.dart';

class SyncthingSyncProvider extends ISyncProvider with ChangeNotifier {
  SyncthingSyncProvider(this._neoSync);

  static const String kProviderId = 'syncthing';

  /// The Syncthing apps NeoSlot can open from its Saves tab.
  static const List<String> syncthingPackages = [
    'com.github.catfriend1.syncthingandroid',
    'com.nutomic.syncthingandroid',
    'research.syncthing.android',
  ];

  static const String _folderKey = 'neoslot_syncthing_folder';
  static const String _recordsKey = 'neoslot_syncthing_records';

  /// Finds a game's saves and where a save belongs (NeoStation's own save
  /// locator; it needs no NeoSync account).
  final NeoSyncProvider _neoSync;
  final _log = LoggerService.instance;

  String? _folder;
  SyncProviderStatus _status = SyncProviderStatus.disconnected;
  String? _lastError;
  DateTime? _lastSync;
  int _lastCopied = 0;
  Map<String, SyncthingRecord> _records = {};
  bool _busy = false;

  /// The Syncthing folder, or null before one is chosen.
  String? get folder => _folder;
  DateTime? get lastSync => _lastSync;
  int get lastCopied => _lastCopied;
  bool get busy => _busy;

  // ── Identity ───────────────────────────────────────────────────────────────

  @override
  String get providerId => kProviderId;

  @override
  SyncProviderMeta get meta => const SyncProviderMeta(
    id: kProviderId,
    name: 'Syncthing',
    description:
        'Keeps your saves in a folder Syncthing shares between your '
        'devices. No account required.',
    author: 'NeoSlot',
  );

  @override
  SyncProviderStatus get status => _status;

  @override
  bool get isAuthenticated => _folder != null;

  @override
  String? get lastError => _lastError;

  // ── Lifecycle ──────────────────────────────────────────────────────────────

  @override
  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    _folder = prefs.getString(_folderKey);
    final raw = prefs.getString(_recordsKey);
    if (raw != null) {
      try {
        final map = jsonDecode(raw);
        if (map is Map) {
          _records = {
            for (final entry in map.entries)
              if (SyncthingRecord.fromJson(entry.value) case final record?)
                entry.key.toString(): record,
          };
        }
      } on FormatException {
        _records = {};
      }
    }
    _checkFolder();
    notifyListeners();
  }

  void _checkFolder() {
    final folder = _folder;
    if (folder == null) {
      _status = SyncProviderStatus.disconnected;
      _lastError = null;
    } else if (Directory(folder).existsSync()) {
      _status = SyncProviderStatus.connected;
      _lastError = null;
    } else {
      _status = SyncProviderStatus.error;
      _lastError = 'Folder not found: $folder';
    }
  }

  /// Uses [path] as the Syncthing folder from now on.
  Future<void> setFolder(String? path) async {
    final prefs = await SharedPreferences.getInstance();
    if (path == null || path.isEmpty) {
      await prefs.remove(_folderKey);
      _folder = null;
    } else {
      await prefs.setString(_folderKey, path);
      _folder = path;
    }
    // Records belong to a folder: a new one starts with none.
    _records = {};
    await prefs.remove(_recordsKey);
    _checkFolder();
    notifyListeners();
  }

  Future<void> _saveRecords() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _recordsKey,
      jsonEncode({
        for (final entry in _records.entries) entry.key: entry.value.toJson(),
      }),
    );
  }

  // ── Authentication ─────────────────────────────────────────────────────────

  @override
  Future<SyncResult> login() async {
    _checkFolder();
    notifyListeners();
    return _status == SyncProviderStatus.connected
        ? SyncResult.ok()
        : SyncResult.fail(SyncError.configInvalid, message: _lastError);
  }

  @override
  Future<void> logout() => setFolder(null);

  // ── Per-game sync ──────────────────────────────────────────────────────────

  @override
  Future<SyncResult> detectGameSaveFiles(GameModel game) async =>
      SyncResult.ok();

  @override
  Future<SyncResult> syncGameSavesBeforeLaunch(
    GameModel game, {
    SyncDeadline? deadline,
  }) => _syncGame(game, toFolder: false, fromFolder: true);

  @override
  Future<SyncResult> syncGameSavesAfterClose(GameModel game) =>
      _syncGame(game, toFolder: true, fromFolder: false);

  Future<SyncResult> _syncGame(
    GameModel game, {
    required bool toFolder,
    required bool fromFolder,
  }) async {
    final root = _readyFolder();
    if (root == null) {
      return SyncResult.fail(SyncError.configInvalid, message: _lastError);
    }
    try {
      final locals = await _neoSync.locateGameSaveFiles(game);
      final pairs = <String, _Pair>{};
      for (final save in locals) {
        final key = _keyOf(save);
        if (key == null) continue;
        pairs[key] = _Pair(key, localPath: save.filePath);
      }
      // Saves already in the folder that this device has none of yet.
      if (fromFolder) {
        final stem = romStem(game.romname);
        for (final key in _folderSaves(root)) {
          if (pairs.containsKey(key) || !isSaveOf(p.basename(key), stem)) {
            continue;
          }
          final targets = await _neoSync.resolveLocalTargetPaths(game, key);
          if (targets.isEmpty) continue;
          pairs[key] = _Pair(key, localPath: targets.first);
        }
      }
      var copied = 0;
      for (final pair in pairs.values) {
        if (await _syncPair(root, pair, toFolder, fromFolder)) copied++;
      }
      await _saveRecords();
      _finish(copied);
      return SyncResult.ok(message: '$copied copied');
    } catch (error, stack) {
      _log.e('Syncthing sync of ${game.romname} failed: $error\n$stack');
      _lastError = error.toString();
      notifyListeners();
      return SyncResult.fail(SyncError.unknown, message: _lastError);
    }
  }

  // ── Whole-library sync ─────────────────────────────────────────────────────

  @override
  Future<SyncResult> fullSync() async {
    final root = _readyFolder();
    if (root == null) {
      return SyncResult.fail(SyncError.configInvalid, message: _lastError);
    }
    if (_busy) return SyncResult.fail(SyncError.busy);
    _busy = true;
    _status = SyncProviderStatus.syncing;
    notifyListeners();
    try {
      final locals = await _neoSync.getLocalSaveFiles();
      var copied = 0;
      for (final save in locals) {
        final key = _keyOf(save);
        if (key == null) continue;
        final pair = _Pair(key, localPath: save.filePath);
        if (await _syncPair(root, pair, true, true)) copied++;
      }
      await _saveRecords();
      _finish(copied);
      return SyncResult.ok(message: '$copied copied');
    } catch (error, stack) {
      _log.e('Syncthing full sync failed: $error\n$stack');
      _lastError = error.toString();
      return SyncResult.fail(SyncError.unknown, message: _lastError);
    } finally {
      _busy = false;
      _checkFolder();
      notifyListeners();
    }
  }

  void _finish(int copied) {
    _lastSync = DateTime.now();
    _lastCopied = copied;
    _lastError = null;
    notifyListeners();
  }

  String? _readyFolder() {
    _checkFolder();
    return _status == SyncProviderStatus.connected ? _folder : null;
  }

  /// Where a save sits in the folder: its path under the emulator's save
  /// root, always starting with `saves/` or `states/`.
  String? _keyOf(LocalSaveFile save) {
    final raw = (save.cloudPath ?? save.relativePath).replaceAll('\\', '/');
    final key = raw.startsWith('saves/') || raw.startsWith('states/')
        ? raw
        : 'saves/$raw';
    return key.split('/').any((part) => part == '..' || part.isEmpty)
        ? null
        : key;
  }

  /// Every save and state in the folder, as keys.
  Iterable<String> _folderSaves(String root) sync* {
    for (final top in const ['saves', 'states']) {
      final dir = Directory(p.join(root, top));
      if (!dir.existsSync()) continue;
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        yield p.relative(entity.path, from: root).replaceAll('\\', '/');
      }
    }
  }

  /// Brings one save and its folder copy together; true when a copy was made.
  Future<bool> _syncPair(
    String root,
    _Pair pair,
    bool toFolder,
    bool fromFolder,
  ) async {
    final folderPath = safeJoin(root, pair.key);
    if (folderPath == null) return false;
    final localFile = File(pair.localPath);
    final folderFile = File(folderPath);
    final local = await _facts(localFile);
    final inFolder = await _facts(folderFile);
    final action = decideSyncthing(
      local: local,
      folder: inFolder,
      record: _records[pair.key],
      toFolder: toFolder,
      fromFolder: fromFolder,
    );
    switch (action) {
      case SyncthingAction.none:
        return false;
      case SyncthingAction.inSync:
        _records[pair.key] = SyncthingRecord(local!, inFolder!);
        return false;
      case SyncthingAction.copyToFolder:
      case SyncthingAction.copyToFolderKeepingFolder:
        if (action.keepsOther && inFolder != null) {
          await _keep(root, folderFile, pair.key);
        }
        await _copy(localFile, folderFile);
      case SyncthingAction.copyFromFolder:
      case SyncthingAction.copyFromFolderKeepingLocal:
        if (local != null) await _keep(root, localFile, pair.key);
        await _copy(folderFile, localFile);
    }
    final after = await _facts(localFile);
    final afterFolder = await _facts(folderFile);
    if (after != null && afterFolder != null) {
      _records[pair.key] = SyncthingRecord(after, afterFolder);
    }
    _log.i('Syncthing: ${action.name} ${pair.key}');
    return true;
  }

  Future<SaveFacts?> _facts(File file) async {
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      return SaveFacts(stat.size, stat.modified.millisecondsSinceEpoch);
    } on FileSystemException {
      return null;
    }
  }

  /// Copies [from] over [to] through a temporary file, keeping its time.
  Future<void> _copy(File from, File to) async {
    final modified = await from.lastModified();
    await to.parent.create(recursive: true);
    final temp = File('${to.path}.neoslot-tmp');
    await from.copy(temp.path);
    await temp.setLastModified(modified);
    await temp.rename(to.path);
  }

  /// A copy of [file] under `kept/` in the folder, dated, before it is
  /// replaced.
  Future<void> _keep(String root, File file, String key) async {
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    final keptPath = safeJoin(root, 'kept/$key.$stamp');
    if (keptPath == null) return;
    final kept = File(keptPath);
    await kept.parent.create(recursive: true);
    await file.copy(kept.path);
  }

  // ── The rest of the contract ───────────────────────────────────────────────

  @override
  Future<SyncResult> uploadSave(
    String gameId,
    File file, {
    String? customFileName,
  }) async {
    final root = _readyFolder();
    if (root == null) return SyncResult.fail(SyncError.configInvalid);
    final target = safeJoin(
      root,
      'saves/${customFileName ?? p.basename(file.path)}',
    );
    if (target == null) return SyncResult.fail(SyncError.configInvalid);
    await _copy(file, File(target));
    return SyncResult.ok();
  }

  @override
  Future<SyncResult> downloadSave(String gameId, String fileId) async {
    final root = _readyFolder();
    if (root == null) return SyncResult.fail(SyncError.configInvalid);
    final source = safeJoin(root, fileId);
    if (source == null || !File(source).existsSync()) {
      return SyncResult.fail(SyncError.fileNotFound);
    }
    return SyncResult.ok(data: File(source));
  }

  @override
  Future<List<SyncFile>> listSaves({String? gameId}) async {
    final root = _readyFolder();
    if (root == null) return const [];
    final files = <SyncFile>[];
    for (final key in _folderSaves(root)) {
      final stat = File(p.join(root, key)).statSync();
      files.add(
        SyncFile(
          id: key,
          fileName: p.basename(key),
          fileSize: stat.size,
          uploadedAt: stat.modified,
          modifiedAt: stat.modified,
        ),
      );
    }
    return files;
  }
}

class _Pair {
  _Pair(this.key, {required this.localPath});

  final String key;
  final String localPath;
}
