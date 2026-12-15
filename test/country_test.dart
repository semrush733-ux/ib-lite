import 'package:b1gtv/country.dart';
import 'package:b1gtv/store.dart';
import 'package:b1gtv/xtream.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

XItem _live(String id, String cat, String name) => XItem(kind: XKind.live, id: id, name: name, categoryId: cat);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Store.init();
  });

  test('a category names its country by word or by tag', () {
    expect(countryOfCategory('UK | Sports'), 'GB');
    expect(countryOfCategory('United Kingdom News'), 'GB');
    expect(countryOfCategory('PK: Entertainment'), 'PK');
    expect(countryOfCategory('|USA| Movies'), 'US');
    expect(countryOfCategory('India Music'), 'IN');
    expect(countryOfCategory('Sports'), isNull);
    expect(countryOfCategory('Kids'), isNull);
  });

  test('a flag is the two letters of the code turned into the flag emoji', () {
    expect(flagEmoji('GB'), '\u{1F1EC}\u{1F1E7}');
    expect(countryName('PK'), 'Pakistan');
  });

  test('with a country chosen, other countries channels are left out; the rest stays', () {
    Store.noteCategories(XKind.live, const [
      XCategory('1', 'UK | Sports'),
      XCategory('2', 'PK | News'),
      XCategory('3', 'Sports'),
    ]);
    // nothing chosen: everything shows
    expect(Store.isHidden(XKind.live, '2'), false);
    Store.setCountry('GB');
    expect(Store.isHidden(XKind.live, '1'), false);
    expect(Store.isHidden(XKind.live, '2'), true);
    expect(Store.isHidden(XKind.live, '3'), false);
    // movies and series are never narrowed
    expect(Store.isHidden(XKind.vod, '2'), false);
    // a channel tagged with another country inside a category that names none
    expect(Store.allowed(_live('a', '3', 'PK: Geo News')), false);
    expect(Store.allowed(_live('b', '3', 'UK: BBC One')), true);
    expect(Store.allowed(_live('c', '3', 'Some Channel')), true);
    Store.setCountry('');
    expect(Store.isHidden(XKind.live, '2'), false);
    expect(Store.allowed(_live('a', '3', 'PK: Geo News')), true);
  });
}
