/// The language of a title in a streaming box (Netflix, Prime Video ...), worked out from the name of
/// its playlist category ("NETFLIX | HINDI") and from the tags in its own name ("|UR| Title",
/// "Title (Hindi)", "Title - Urdu"). Nothing is guessed from the title's words: "French Kiss" stays
/// "unknown", only a tag counts.
class StreamLang {
  const StreamLang(this.name, this.words, this.codes);
  final String name;

  /// Whole words that name the language (a category called "Netflix Hindi Movies").
  final List<String> words;

  /// Short codes, accepted only as a tag ("|HI|", "[hi]", "HI -").
  final List<String> codes;
}

const kStreamLangs = <StreamLang>[
  StreamLang('English', ['english'], ['en', 'eng', 'uk', 'us']),
  StreamLang('Hindi', ['hindi', 'bollywood'], ['hi', 'hin']),
  StreamLang('Urdu', ['urdu', 'pakistani'], ['ur', 'pk']),
  StreamLang('Punjabi', ['punjabi'], ['pa', 'pun']),
  StreamLang('Arabic', ['arabic'], ['ar', 'ara']),
  StreamLang('Turkish', ['turkish'], ['tr', 'tur']),
  StreamLang('Spanish', ['spanish', 'latino', 'espanol'], ['es', 'spa']),
  StreamLang('French', ['french', 'francais'], ['fr', 'fra']),
  StreamLang('German', ['german', 'deutsch'], ['de', 'ger', 'deu']),
  StreamLang('Italian', ['italian', 'italiano'], ['it', 'ita']),
  StreamLang('Portuguese', ['portuguese', 'brazilian'], ['pt', 'por', 'br']),
  StreamLang('Korean', ['korean'], ['kr', 'ko', 'kor']),
  StreamLang('Japanese', ['japanese'], ['jp', 'ja', 'jpn']),
  StreamLang('Chinese', ['chinese', 'mandarin', 'cantonese'], ['cn', 'zh', 'chi']),
  StreamLang('Tamil', ['tamil'], ['ta']),
  StreamLang('Telugu', ['telugu'], ['te']),
  StreamLang('Malayalam', ['malayalam'], ['ml']),
  StreamLang('Bengali', ['bengali', 'bangla'], ['bn']),
  StreamLang('Persian', ['persian', 'farsi'], ['fa']),
  StreamLang('Russian', ['russian'], ['ru']),
  StreamLang('Polish', ['polish'], ['pl']),
  StreamLang('Dutch', ['dutch'], ['nl']),
  StreamLang('Multi language', ['multi', 'dual', 'dubbed'], []),
];

/// The "Other" group of a box: titles with no language tag.
const kOtherLang = 'Other';

String? _byWordOrCode(String token) {
  final t = token.trim().toLowerCase();
  if (t.isEmpty) return null;
  for (final l in kStreamLangs) {
    if (l.words.contains(t) || l.codes.contains(t)) return l.name;
  }
  return null;
}

// Three kinds of tag, looked for one by one so that none hides another:
// at the start ("EN | ..." / "Hindi - ..."), in brackets ("[HI]", "(Urdu)", "|UR|") and at the end ("... - Urdu").
final _tagStart = RegExp(r'^\s*([A-Za-z]{2,10})\s*[|:\-]');
final _tagBracket = RegExp(r'(?<=[\[\(|])\s*([A-Za-z]{2,10})\s*(?=[\]\)|])');
final _tagEnd = RegExp(r'[\-–|]\s*([A-Za-z]{3,10})\s*$');

String? _fromTags(String raw) {
  final start = _tagStart.firstMatch(raw)?.group(1);
  if (start != null) {
    final found = _byWordOrCode(start);
    if (found != null) return found;
  }
  for (final m in _tagBracket.allMatches(raw)) {
    final found = _byWordOrCode(m.group(1) ?? '');
    if (found != null) return found;
  }
  final end = _tagEnd.firstMatch(raw)?.group(1);
  return end == null ? null : _byWordOrCode(end);
}

/// Language of a title ([title]) that sits in the playlist category [category]; null when neither says.
String? languageOf(String category, String title) {
  if (category.trim().isNotEmpty) {
    final n = ' ${category.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim()} ';
    for (final l in kStreamLangs) {
      for (final w in l.words) {
        if (n.contains(' $w ')) return l.name;
      }
    }
    final tagged = _fromTags(category);
    if (tagged != null) return tagged;
  }
  return _fromTags(title);
}
