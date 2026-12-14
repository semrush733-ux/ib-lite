import 'package:b1gtv/store.dart';
import 'package:b1gtv/theme.dart';
import 'package:b1gtv/themes.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Store.init();
    AppThemes.index = 0;
  });

  test('recent searches: newest first, no repeats, at most 8, can be cleared', () {
    for (final q in ['a1', 'film one', 'Film One', 'x', 'news', 'sport', 'kids', 'cartoon', 'music', 'drama']) {
      Store.addRecentSearch(q);
    }
    final l = Store.recentSearches;
    expect(l.first, 'drama');
    expect(l.length, 8);
    expect(l.where((e) => e.toLowerCase() == 'film one').length <= 1, true);
    expect(l.contains('x'), false); // too short to keep
    Store.clearRecentSearches();
    expect(Store.recentSearches, isEmpty);
  });

  test('the theme colours follow the chosen set and the default is the original look', () {
    expect(C.accent.toARGB32(), 0xFFE3262F);
    expect(C.bg.toARGB32(), 0xFF0E0A0B);
    AppThemes.index = 1;
    expect(C.accent.toARGB32(), 0xFF2F80ED);
    expect(C.panel.toARGB32(), 0xFF101722);
    Store.setThemeIndex(3);
    expect(Store.themeIndex, 3);
  });
}
