import 'package:b1gtv/store.dart';
import 'package:b1gtv/xtream.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

XItem ch(String id, [String name = '']) => XItem(kind: XKind.live, id: id, name: name.isEmpty ? 'Channel $id' : name, categoryId: '1');

List<String> favIds() => Store.favourites(XKind.live).map((i) => i.id).toList();

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Store.init();
  });

  group('favourites in the customer\'s own order', () {
    test('new favourites go first, and can be moved', () {
      for (final id in ['1', '2', '3']) {
        Store.toggleFavourite(ch(id));
      }
      expect(favIds(), ['3', '2', '1']);
      expect(Store.moveFavourite(ch('1'), toTop: true), true);
      expect(favIds(), ['1', '3', '2']);
      expect(Store.moveFavourite(ch('1'), delta: 1), true);
      expect(favIds(), ['3', '1', '2']);
      expect(Store.moveFavourite(ch('2'), delta: 1), false); // already last
      expect(Store.moveFavourite(ch('3'), delta: -1), false); // already first
      expect(Store.moveFavourite(ch('9'), delta: 1), false); // not a favourite
    });

    test('the order is kept after the app restarts', () async {
      for (final id in ['1', '2', '3']) {
        Store.toggleFavourite(ch(id));
      }
      Store.moveFavourite(ch('1'), toTop: true);
      await Store.init(); // reads the saved lists again
      expect(favIds(), ['1', '3', '2']);
    });
  });

  group('hiding one channel', () {
    test('a hidden channel is not allowed, shown again it is', () {
      expect(Store.allowed(ch('5')), true);
      Store.setItemHidden(ch('5'), true);
      expect(Store.isItemHidden(ch('5')), true);
      expect(Store.allowed(ch('5')), false);
      expect(Store.allowed(ch('6')), true);
      expect(Store.hiddenItems().map((i) => i.id), ['5']);
      Store.setItemHidden(ch('5'), false);
      expect(Store.allowed(ch('5')), true);
      expect(Store.hiddenItems(), isEmpty);
    });

    test('hiding a favourite takes it off the favourites', () {
      Store.toggleFavourite(ch('5'));
      Store.setItemHidden(ch('5'), true);
      expect(Store.isFavourite(ch('5')), false);
    });

    test('Show all brings everything back', () {
      Store.setItemHidden(ch('1'), true);
      Store.setItemHidden(ch('2'), true);
      Store.clearHiddenItems();
      expect(Store.hiddenItems(), isEmpty);
      expect(Store.allowed(ch('1')), true);
    });

    test('hidden channels survive a restart', () async {
      Store.setItemHidden(ch('7'), true);
      await Store.init();
      expect(Store.isItemHidden(ch('7')), true);
    });
  });

  group('sync between devices', () {
    test('nothing to send on a new device, something once a favourite exists', () {
      expect(Store.syncHasData, false);
      Store.toggleFavourite(ch('1'));
      expect(Store.syncHasData, true);
      expect(Store.syncDirty, true);
    });

    test('the website\'s lists replace this device\'s when only the website changed', () {
      Store.toggleFavourite(ch('1'));
      final remote = {
        'fav_live': ['{"k":"live","id":"8","n":"Eight"}', '{"k":"live","id":"9","n":"Nine"}'],
        'fav_vod': <String>[],
        'fav_series': <String>[],
        'hidden': ['{"k":"live","id":"4","n":"Four"}'],
      };
      Store.syncApply(remote, merge: false);
      expect(favIds(), ['8', '9']);
      expect(Store.isItemHidden(ch('4')), true);
    });

    test('when both sides changed, the two lists are joined', () {
      Store.toggleFavourite(ch('1'));
      Store.toggleFavourite(ch('2')); // local: 2, 1
      final remote = {
        'fav_live': ['{"k":"live","id":"9","n":"Nine"}', '{"k":"live","id":"1","n":"Channel 1"}'],
        'fav_vod': <String>[],
        'fav_series': <String>[],
        'hidden': <String>[],
      };
      Store.syncApply(remote, merge: true);
      expect(favIds(), ['9', '1', '2']);
    });

    test('a snapshot can be applied back unchanged', () {
      Store.toggleFavourite(ch('1'));
      Store.toggleFavourite(ch('2'));
      Store.setItemHidden(ch('3'), true);
      final snap = Store.syncSnapshot();
      Store.toggleFavourite(ch('7'));
      Store.syncApply(snap, merge: false);
      expect(favIds(), ['2', '1']);
      expect(Store.isItemHidden(ch('3')), true);
    });

    test('where a film was left follows the account, the further spot wins when joining', () {
      Store.setResume('movie:1', 600);
      Store.setResume('movie:2', 90);
      expect(Store.syncDirty, true);
      expect(Store.syncSnapshot()['resume'], {'movie:1': 600, 'movie:2': 90});
      Store.syncApply({'resume': {'movie:1': 1200, 'movie:3': 45}}, merge: true);
      expect(Store.resume('movie:1'), 1200);
      expect(Store.resume('movie:2'), 90);
      expect(Store.resume('movie:3'), 45);
      Store.syncApply({'resume': {'movie:3': 50}}, merge: false);
      expect(Store.resume('movie:1'), 0);
      expect(Store.resume('movie:3'), 50);
    });

    test('a small step in a film does not trigger a send, a clear does', () {
      Store.setResume('movie:5', 300);
      Store.setSyncDirty(false);
      Store.setResume('movie:5', 310);
      expect(Store.syncDirty, false);
      Store.setResume('movie:5', 0);
      expect(Store.syncDirty, true);
    });
  });
}
