import 'package:b1gtv/stream_lang.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('streaming boxes: language of a title', () {
    test('the category name says it', () {
      expect(languageOf('NETFLIX HINDI MOVIES', 'Some Film'), 'Hindi');
      expect(languageOf('EN | Netflix Movies', 'Some Film'), 'English');
      expect(languageOf('NETFLIX MULTI AUDIO', 'Some Film'), 'Multi language');
      expect(languageOf('NF | HI | Series', 'Some Film'), 'Hindi');
    });

    test('a tag in the title says it', () {
      expect(languageOf('AMAZON PRIME', '|UR| Title'), 'Urdu');
      expect(languageOf('AMAZON PRIME', 'Title (Hindi)'), 'Hindi');
      expect(languageOf('AMAZON PRIME', 'Title - Urdu'), 'Urdu');
    });

    test('words of a title are never taken for a language', () {
      expect(languageOf('AMAZON PRIME', 'French Kiss'), isNull);
      expect(languageOf('NETFLIX', 'Spider-Man'), isNull);
      expect(languageOf('NETFLIX', 'Dark (2017)'), isNull);
      expect(languageOf('Netflix Pakistan', 'Some Film'), isNull);
    });
  });
}
