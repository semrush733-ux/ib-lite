import 'package:flutter_test/flutter_test.dart';
import 'package:b1gtv/search_pad.dart';
import 'package:b1gtv/xtream.dart';

XItem _i(String id, String name) => XItem(kind: XKind.vod, id: id, name: name);

void main() {
  final index = SuggestIndex()..add([
    _i('1', 'Money Heist [Hindi]'),
    _i('2', 'Money Heist'),
    _i('3', 'The Money Pit'),
    _i('4', 'Heist (2015)'),
    _i('5', 'Spider-Man: No Way Home'),
    _i('6', 'Dark [Hindi]'),
  ]);
  List<String> names(String q) => [for (final i in index.suggest(q)) i.name];

  test('names that start with the typed letters come first', () {
    expect(names('mon').first, startsWith('Money Heist'));
    expect(names('money h').first, startsWith('Money Heist'));
  });
  test('one suggestion per film, not one per language tag', () {
    expect(names('money heist').length, 1);
  });
  test('typed words may start any word of the name', () {
    expect(names('heist'), contains('Heist (2015)'));
    expect(names('pit'), contains('The Money Pit'));
  });
  test('Spider-Man is found with spider man and with spiderman', () {
    expect(names('spider man'), ['Spider-Man: No Way Home']);
    expect(names('spiderman'), ['Spider-Man: No Way Home']);
  });
  test('nothing typed, nothing suggested', () {
    expect(names('  '), isEmpty);
  });  test('typing key by key gives the same answer as asking at once', () {
    final typed = SuggestIndex()..add([for (final i in index.suggest('m')) i]);
    expect(typed.length, greaterThan(0));
    for (final q in ['mo', 'mon', 'mone', 'money', 'money h', 'money he']) {
      index.suggest(q);
    }
    final fresh = SuggestIndex()..add([
      _i('1', 'Money Heist [Hindi]'),
      _i('2', 'Money Heist'),
      _i('3', 'The Money Pit'),
      _i('4', 'Heist (2015)'),
      _i('5', 'Spider-Man: No Way Home'),
      _i('6', 'Dark [Hindi]'),
    ]);
    expect([for (final i in index.suggest('money hei')) i.name], [for (final i in fresh.suggest('money hei')) i.name]);
    // Deleting a letter starts from the whole list again.
    expect(names('mon').first, startsWith('Money Heist'));
  });
  test('a one-letter key shows only titles that begin with it', () {
    expect(names('d'), ['Dark [Hindi]']);
  });
}
