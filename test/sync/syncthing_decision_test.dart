import 'package:neostation/sync/syncthing/syncthing_decision.dart';
import 'package:test/test.dart';

void main() {
  const a = SaveFacts(8192, 1000000);
  const aRounded = SaveFacts(8192, 1001500);
  const b = SaveFacts(8192, 2000000);
  const c = SaveFacts(4096, 3000000);

  group('decideSyncthing', () {
    test('a save on one side only is copied to the other', () {
      expect(
        decideSyncthing(local: a, folder: null, record: null),
        SyncthingAction.copyToFolder,
      );
      expect(
        decideSyncthing(local: null, folder: a, record: null),
        SyncthingAction.copyFromFolder,
      );
      expect(
        decideSyncthing(local: null, folder: null, record: null),
        SyncthingAction.none,
      );
    });

    test('copies within the time tolerance are in sync', () {
      expect(
        decideSyncthing(local: a, folder: aRounded, record: null),
        SyncthingAction.inSync,
      );
    });

    test('only the side that changed since the last sync is copied', () {
      const record = SyncthingRecord(a, a);
      expect(
        decideSyncthing(local: b, folder: a, record: record),
        SyncthingAction.copyToFolder,
      );
      expect(
        decideSyncthing(local: a, folder: b, record: record),
        SyncthingAction.copyFromFolder,
      );
    });

    test('both changed: the newer wins and the other is kept', () {
      const record = SyncthingRecord(a, a);
      expect(
        decideSyncthing(local: b, folder: c, record: record),
        SyncthingAction.copyFromFolderKeepingLocal,
      );
      expect(
        decideSyncthing(local: c, folder: b, record: record),
        SyncthingAction.copyToFolderKeepingFolder,
      );
      expect(
        decideSyncthing(local: c, folder: b, record: null),
        SyncthingAction.copyToFolderKeepingFolder,
      );
    });

    test('a copy the direction does not allow is left for later', () {
      const record = SyncthingRecord(a, a);
      expect(
        decideSyncthing(
          local: b,
          folder: a,
          record: record,
          toFolder: false,
        ),
        SyncthingAction.none,
      );
      expect(
        decideSyncthing(
          local: a,
          folder: b,
          record: record,
          fromFolder: false,
        ),
        SyncthingAction.none,
      );
    });

    test('records survive JSON', () {
      const record = SyncthingRecord(a, b);
      final back = SyncthingRecord.fromJson(record.toJson());
      expect(back?.local, a);
      expect(back?.folder, b);
      expect(SyncthingRecord.fromJson('nope'), isNull);
    });
  });

  test('isSaveOf matches RetroArch names after the ROM', () {
    expect(isSaveOf('Golden Sun.srm', 'Golden Sun'), isTrue);
    expect(isSaveOf('golden sun.state1', 'Golden Sun'), isTrue);
    expect(isSaveOf('Golden Sun 2.srm', 'Golden Sun'), isFalse);
    expect(isSaveOf('Golden Sun', 'Golden Sun'), isFalse);
    expect(isSaveOf('x.srm', ''), isFalse);
  });
}
