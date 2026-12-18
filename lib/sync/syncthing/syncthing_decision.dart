/// What NeoSlot's Syncthing sync does with one save: the copy in the
/// emulator's folder ("local") and the copy in the Syncthing folder
/// ("folder"), against the pair as they stood after the last sync.
///
/// Syncthing carries the folder between devices; this only keeps each save
/// and its folder copy the same. Nothing is ever lost: when both copies
/// changed since the last sync, the newer one wins and the other is kept as
/// a dated copy ([SyncthingAction.keepsOther]).
library;

/// A file's size and modification time, as compared here.
class SaveFacts {
  const SaveFacts(this.size, this.modifiedMs);

  final int size;
  final int modifiedMs;

  /// Two times this close are one: file systems round them (FAT to two
  /// seconds), and Syncthing keeps them as they were.
  static const int toleranceMs = 2000;

  bool sameAs(SaveFacts other) =>
      size == other.size &&
      (modifiedMs - other.modifiedMs).abs() <= toleranceMs;

  Map<String, int> toJson() => {'s': size, 'm': modifiedMs};

  static SaveFacts? fromJson(Object? json) {
    if (json is! Map) return null;
    final s = json['s'];
    final m = json['m'];
    if (s is! int || m is! int) return null;
    return SaveFacts(s, m);
  }

  @override
  bool operator ==(Object other) =>
      other is SaveFacts &&
      other.size == size &&
      other.modifiedMs == modifiedMs;

  @override
  int get hashCode => Object.hash(size, modifiedMs);
}

/// The pair as it stood when it was last in sync.
class SyncthingRecord {
  const SyncthingRecord(this.local, this.folder);

  final SaveFacts local;
  final SaveFacts folder;

  Map<String, Object> toJson() => {'l': local.toJson(), 'f': folder.toJson()};

  static SyncthingRecord? fromJson(Object? json) {
    if (json is! Map) return null;
    final local = SaveFacts.fromJson(json['l']);
    final folder = SaveFacts.fromJson(json['f']);
    if (local == null || folder == null) return null;
    return SyncthingRecord(local, folder);
  }
}

enum SyncthingAction {
  /// Both copies are the same: only the record is brought up to date.
  inSync,

  /// The local save goes to the folder.
  copyToFolder,

  /// The folder's copy goes to the local save (the local one is kept first
  /// when there is one).
  copyFromFolder,

  /// Both changed and the local one is newer: it goes to the folder, the
  /// folder's copy is kept.
  copyToFolderKeepingFolder,

  /// Both changed and the folder's is newer: it comes in, the local one is
  /// kept.
  copyFromFolderKeepingLocal,

  /// Neither copy exists, or the direction asked for doesn't allow the copy
  /// this save needs.
  none;

  bool get toFolder =>
      this == copyToFolder || this == copyToFolderKeepingFolder;
  bool get fromFolder =>
      this == copyFromFolder || this == copyFromFolderKeepingLocal;
  bool get keepsOther =>
      this == copyToFolderKeepingFolder || this == copyFromFolderKeepingLocal;
}

/// What to do with one save. [toFolder] and [fromFolder] say which ways
/// copies may go now: before a game starts only from the folder, after it
/// closes only to it, Sync Now both.
SyncthingAction decideSyncthing({
  required SaveFacts? local,
  required SaveFacts? folder,
  required SyncthingRecord? record,
  bool toFolder = true,
  bool fromFolder = true,
}) {
  SyncthingAction allowed(SyncthingAction action) {
    if (action.toFolder && !toFolder) return SyncthingAction.none;
    if (action.fromFolder && !fromFolder) return SyncthingAction.none;
    return action;
  }

  if (local == null && folder == null) return SyncthingAction.none;
  if (folder == null) return allowed(SyncthingAction.copyToFolder);
  if (local == null) return allowed(SyncthingAction.copyFromFolder);
  if (local.sameAs(folder)) return SyncthingAction.inSync;

  final localChanged = record == null || !local.sameAs(record.local);
  final folderChanged = record == null || !folder.sameAs(record.folder);
  if (localChanged && !folderChanged) {
    return allowed(SyncthingAction.copyToFolder);
  }
  if (folderChanged && !localChanged) {
    return allowed(SyncthingAction.copyFromFolder);
  }
  // Both changed, or never synced and different: the newer wins, the other
  // is kept.
  return folder.modifiedMs > local.modifiedMs
      ? allowed(SyncthingAction.copyFromFolderKeepingLocal)
      : allowed(SyncthingAction.copyToFolderKeepingFolder);
}

/// Whether [fileName] is a save or state RetroArch names after [romStem]
/// (`Game.srm`, `Game.state1`, `Game.state.auto`), so a save already in
/// the folder is found for its game on a device that has none yet.
bool isSaveOf(String fileName, String romStem) {
  if (romStem.isEmpty) return false;
  final name = fileName.toLowerCase();
  final stem = romStem.toLowerCase();
  return name.length > stem.length + 1 && name.startsWith('$stem.');
}
