import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'theme.dart';

/// A country a live channel can belong to, as playlists name it: "UK | Sports", "PK: News",
/// "|USA| Movies", "India Entertainment".
class Country {
  const Country(this.code, this.name, this.words, [this.tags = const []]);

  /// ISO 3166 code (GB for the United Kingdom): also what the flag is made from.
  final String code;
  final String name;

  /// Whole words (or word groups) that name it anywhere in a category's name.
  final List<String> words;

  /// Short codes, accepted only as a tag ("UK |", "[PK]", "- IN").
  final List<String> tags;
}

const kCountries = <Country>[
  Country('GB', 'United Kingdom', ['uk', 'united kingdom', 'britain', 'british', 'england', 'scotland', 'wales'], ['gb', 'uk']),
  Country('US', 'United States', ['usa', 'united states', 'america', 'american'], ['us']),
  Country('PK', 'Pakistan', ['pakistan', 'pakistani'], ['pk', 'pak']),
  Country('IN', 'India', ['india', 'indian'], ['in', 'ind']),
  Country('BD', 'Bangladesh', ['bangladesh', 'bangladeshi'], ['bd']),
  Country('LK', 'Sri Lanka', ['sri lanka', 'srilanka'], ['lk']),
  Country('NP', 'Nepal', ['nepal', 'nepali'], ['np']),
  Country('AF', 'Afghanistan', ['afghanistan', 'afghan'], ['af']),
  Country('IR', 'Iran', ['iran', 'iranian'], ['ir']),
  Country('AE', 'United Arab Emirates', ['uae', 'emirates', 'dubai', 'abu dhabi'], ['ae']),
  Country('SA', 'Saudi Arabia', ['saudi', 'saudi arabia', 'ksa'], ['sa', 'ksa']),
  Country('QA', 'Qatar', ['qatar'], ['qa']),
  Country('KW', 'Kuwait', ['kuwait'], ['kw']),
  Country('BH', 'Bahrain', ['bahrain'], ['bh']),
  Country('OM', 'Oman', ['oman'], ['om']),
  Country('IQ', 'Iraq', ['iraq', 'iraqi'], ['iq']),
  Country('JO', 'Jordan', ['jordan'], ['jo']),
  Country('LB', 'Lebanon', ['lebanon', 'lebanese'], ['lb']),
  Country('SY', 'Syria', ['syria'], ['sy']),
  Country('YE', 'Yemen', ['yemen'], ['ye']),
  Country('EG', 'Egypt', ['egypt', 'egyptian'], ['eg']),
  Country('MA', 'Morocco', ['morocco', 'moroccan'], ['ma']),
  Country('DZ', 'Algeria', ['algeria', 'algerian'], ['dz']),
  Country('TN', 'Tunisia', ['tunisia', 'tunisian'], ['tn']),
  Country('LY', 'Libya', ['libya'], ['ly']),
  Country('SD', 'Sudan', ['sudan'], ['sd']),
  Country('TR', 'Turkey', ['turkey', 'turkish', 'turkiye'], ['tr', 'tur']),
  Country('IL', 'Israel', ['israel', 'israeli'], ['il']),
  Country('CA', 'Canada', ['canada', 'canadian'], ['ca', 'can']),
  Country('MX', 'Mexico', ['mexico', 'mexican'], ['mx']),
  Country('BR', 'Brazil', ['brazil', 'brasil', 'brazilian'], ['br', 'bra']),
  Country('AR', 'Argentina', ['argentina'], ['arg']),
  Country('CO', 'Colombia', ['colombia'], ['co', 'col']),
  Country('CL', 'Chile', ['chile'], ['cl']),
  Country('PE', 'Peru', ['peru'], ['pe']),
  Country('VE', 'Venezuela', ['venezuela'], ['ve']),
  Country('ES', 'Spain', ['spain', 'espana', 'spanish'], ['es', 'esp']),
  Country('PT', 'Portugal', ['portugal', 'portuguese'], ['pt', 'por']),
  Country('FR', 'France', ['france', 'french', 'francais'], ['fr', 'fra']),
  Country('DE', 'Germany', ['germany', 'german', 'deutschland'], ['de', 'ger', 'deu']),
  Country('AT', 'Austria', ['austria', 'osterreich'], ['at']),
  Country('CH', 'Switzerland', ['switzerland', 'swiss'], ['ch']),
  Country('IT', 'Italy', ['italy', 'italian', 'italia'], ['it', 'ita']),
  Country('NL', 'Netherlands', ['netherlands', 'dutch', 'holland'], ['nl']),
  Country('BE', 'Belgium', ['belgium', 'belgian'], ['be']),
  Country('IE', 'Ireland', ['ireland', 'irish'], ['ie']),
  Country('SE', 'Sweden', ['sweden', 'swedish'], ['se']),
  Country('NO', 'Norway', ['norway', 'norwegian'], ['no', 'nor']),
  Country('DK', 'Denmark', ['denmark', 'danish'], ['dk']),
  Country('FI', 'Finland', ['finland', 'finnish'], ['fi']),
  Country('IS', 'Iceland', ['iceland'], ['is']),
  Country('PL', 'Poland', ['poland', 'polish'], ['pl']),
  Country('CZ', 'Czechia', ['czech', 'czechia'], ['cz']),
  Country('SK', 'Slovakia', ['slovakia', 'slovak'], ['sk']),
  Country('HU', 'Hungary', ['hungary', 'hungarian'], ['hu']),
  Country('RO', 'Romania', ['romania', 'romanian'], ['ro']),
  Country('BG', 'Bulgaria', ['bulgaria', 'bulgarian'], ['bg']),
  Country('GR', 'Greece', ['greece', 'greek'], ['gr']),
  Country('CY', 'Cyprus', ['cyprus'], ['cy']),
  Country('RS', 'Serbia', ['serbia', 'serbian'], ['rs']),
  Country('HR', 'Croatia', ['croatia', 'croatian'], ['hr']),
  Country('BA', 'Bosnia', ['bosnia'], ['ba']),
  Country('AL', 'Albania', ['albania', 'albanian'], ['al']),
  Country('SI', 'Slovenia', ['slovenia'], ['si']),
  Country('MK', 'North Macedonia', ['macedonia'], ['mk']),
  Country('LT', 'Lithuania', ['lithuania'], ['lt']),
  Country('LV', 'Latvia', ['latvia'], ['lv']),
  Country('EE', 'Estonia', ['estonia'], ['ee']),
  Country('RU', 'Russia', ['russia', 'russian'], ['ru', 'rus']),
  Country('UA', 'Ukraine', ['ukraine', 'ukrainian'], ['ua']),
  Country('KZ', 'Kazakhstan', ['kazakhstan'], ['kz']),
  Country('AZ', 'Azerbaijan', ['azerbaijan'], ['az']),
  Country('GE', 'Georgia', ['georgia'], ['ge']),
  Country('AM', 'Armenia', ['armenia'], ['am']),
  Country('CN', 'China', ['china', 'chinese'], ['cn', 'chn']),
  Country('HK', 'Hong Kong', ['hong kong', 'hongkong'], ['hk']),
  Country('TW', 'Taiwan', ['taiwan'], ['tw']),
  Country('JP', 'Japan', ['japan', 'japanese'], ['jp', 'jpn']),
  Country('KR', 'South Korea', ['korea', 'korean'], ['kr', 'kor']),
  Country('TH', 'Thailand', ['thailand', 'thai'], ['th']),
  Country('VN', 'Vietnam', ['vietnam', 'vietnamese'], ['vn']),
  Country('MY', 'Malaysia', ['malaysia', 'malaysian'], ['my']),
  Country('SG', 'Singapore', ['singapore'], ['sg']),
  Country('ID', 'Indonesia', ['indonesia', 'indonesian'], ['id']),
  Country('PH', 'Philippines', ['philippines', 'filipino'], ['ph']),
  Country('AU', 'Australia', ['australia', 'australian'], ['au', 'aus']),
  Country('NZ', 'New Zealand', ['new zealand'], ['nz']),
  Country('ZA', 'South Africa', ['south africa'], ['za']),
  Country('NG', 'Nigeria', ['nigeria', 'nigerian'], ['ng']),
  Country('KE', 'Kenya', ['kenya'], ['ke']),
  Country('GH', 'Ghana', ['ghana'], ['gh']),
  Country('SO', 'Somalia', ['somalia', 'somali'], ['so']),
  Country('ET', 'Ethiopia', ['ethiopia'], ['et']),
];

final Map<String, Country> _byCode = {for (final c in kCountries) c.code: c};

Country? countryByCode(String code) => _byCode[code];

String countryName(String code) => _byCode[code]?.name ?? code;

String? _byWordOrTag(String token, {bool tag = false}) {
  final t = token.trim().toLowerCase();
  if (t.isEmpty) return null;
  for (final c in kCountries) {
    if (c.tags.contains(t)) return c.code;
    if (!tag && c.words.contains(t)) return c.code;
  }
  return null;
}

final _tagStart = RegExp(r'^\s*([A-Za-z]{2,4})\s*[|:\-]');
final _tagBracket = RegExp(r'(?<=[\[\(|])\s*([A-Za-z]{2,4})\s*(?=[\]\)|])');
final _tagEnd = RegExp(r'[\-–|]\s*([A-Za-z]{2,4})\s*$');

/// The country named by a short tag in [raw] ("UK | BBC One", "[PK] Geo News", "Sky Sports - UK").
String? countryTag(String raw) {
  final start = _tagStart.firstMatch(raw)?.group(1);
  if (start != null) {
    final found = _byWordOrTag(start, tag: true);
    if (found != null) return found;
  }
  for (final m in _tagBracket.allMatches(raw)) {
    final found = _byWordOrTag(m.group(1) ?? '', tag: true);
    if (found != null) return found;
  }
  final end = _tagEnd.firstMatch(raw)?.group(1);
  return end == null ? null : _byWordOrTag(end, tag: true);
}

/// The country of a playlist category, from its name ("United Kingdom Sports", "PK | News"); null
/// when the name does not say ("Sports", "News").
String? countryOfCategory(String name) {
  if (name.trim().isEmpty) return null;
  final n = ' ${name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim()} ';
  for (final c in kCountries) {
    for (final w in c.words) {
      if (n.contains(' $w ')) return c.code;
    }
  }
  return countryTag(name);
}

/// The flag as a picture of two letters turned into the flag emoji.
String flagEmoji(String code) {
  if (code.length != 2) return '';
  return String.fromCharCodes([for (final u in code.toUpperCase().codeUnits) 0x1F1E6 + (u - 0x41)]);
}

/// A flag where the system draws flag emoji (Android, iPhone, Mac); elsewhere (browser TVs, Windows)
/// a small badge with the country's letters, so nothing shows as an empty box.
class CountryFlag extends StatelessWidget {
  const CountryFlag(this.code, {super.key, this.size = 16});
  final String code;
  final double size;

  static bool get _emoji =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.macOS);

  @override
  Widget build(BuildContext context) {
    if (_emoji) {
      return Text(flagEmoji(code), style: TextStyle(fontSize: size, height: 1.0), textScaler: TextScaler.noScaling);
    }
    return Container(
      padding: EdgeInsets.symmetric(horizontal: size * 0.3, vertical: size * 0.12),
      decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(4), border: Border.all(color: C.dim.withValues(alpha: 0.5))),
      child: Text(code, style: TextStyle(fontSize: size * 0.62, fontWeight: FontWeight.w800, height: 1.0, color: C.text)),
    );
  }
}
