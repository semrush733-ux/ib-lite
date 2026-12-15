import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'input_mode.dart';
import 'store.dart';
import 'theme.dart';
import 'voice.dart';
import 'widgets.dart';
import 'xtream.dart';

const _accentFrom = 'àáâãäåèéêëìíîïòóôõöùúûüçñ';
const _accentTo = 'aaaaaaeeeeiiiiooooouuuucn';

/// Lower case, letters and digits only ("Spider-Man" and "spider man" read the same). Plain code-unit
/// checks, no regular expressions: this runs over every title of the playlist.
String searchNorm(String s) {
  final b = StringBuffer();
  var space = true; // swallows leading and doubled spaces
  for (final u in s.toLowerCase().codeUnits) {
    var c = u;
    if (c >= 0xE0 && c <= 0xFF) {
      final k = _accentFrom.indexOf(String.fromCharCode(c));
      if (k >= 0) c = _accentTo.codeUnitAt(k);
    }
    final keep = (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) || (c >= 0x600 && c <= 0x6FF) || (c >= 0x900 && c <= 0x97F);
    if (keep) {
      b.writeCharCode(c);
      space = false;
    } else if (!space) {
      b.write(' ');
      space = true;
    }
  }
  final r = b.toString();
  return r.endsWith(' ') ? r.substring(0, r.length - 1) : r;
}

final _tags = RegExp(r'[\[\(][^\]\)]*[\]\)]');

class _Entry {
  _Entry(this.item, String name)
      : norm = searchNorm(name),
        key = searchNorm(name.replaceAll(_tags, ' ')) {
    words = norm.split(' ');
    joined = norm.replaceAll(' ', '');
  }
  final XItem item;
  final String norm;
  late final List<String> words;
  late final String joined;

  /// The name without its "[Hindi]" / "(2020)" tags: one suggestion per film, not one per tag.
  final String key;
}

/// The titles of a playlist, ready to be asked "what starts like this?" after every key. It is filled
/// in small slices ([add]) so a big playlist never freezes the screen, and it answers from whatever
/// is in already.
class SuggestIndex {
  final List<_Entry> _entries = [];

  // The last answer's loose matches: the next key usually only narrows them.
  String _lastQ = '';
  List<_Entry> _lastPool = const [];
  int _lastCount = -1;

  int get length => _entries.length;

  void add(Iterable<XItem> items) {
    for (final i in items) {
      _entries.add(_Entry(i, i.name));
    }
  }

  /// Up to [limit] titles for what has been typed so far: names that start with it first, then
  /// names where every typed word starts a word, then names that contain the letters anywhere.
  List<XItem> suggest(String typed, {int limit = 8}) {
    final q = searchNorm(typed);
    if (q.isEmpty) return const [];
    final words = q.split(' ');
    final starts = <_Entry>[], prefixes = <_Entry>[], contains = <_Entry>[];
    const cap = 60;
    if (q.length < 2) {
      // One letter: only the titles that begin with it (everything else would be noise).
      for (final e in _entries) {
        if (e.norm.startsWith(q) && starts.length < cap) starts.add(e);
        if (starts.length >= cap) break;
      }
    } else {
      final narrow = _lastQ.isNotEmpty && q.startsWith(_lastQ) && _lastCount == _entries.length;
      final pool = narrow ? _lastPool : _entries;
      final loose = <_Entry>[];
      for (final e in pool) {
        var all = true;
        for (final w in words) {
          if (!e.norm.contains(w) && !e.joined.contains(w)) {
            all = false;
            break;
          }
        }
        if (!all) continue;
        loose.add(e);
        if (e.norm.startsWith(q)) {
          if (starts.length < cap) starts.add(e);
        } else if (words.every((w) => e.words.any((n) => n.startsWith(w)))) {
          if (prefixes.length < cap) prefixes.add(e);
        } else if (contains.length < cap) {
          contains.add(e);
        }
      }
      _lastQ = q;
      _lastPool = loose;
      _lastCount = _entries.length;
    }
    int byLength(_Entry a, _Entry b) {
      final c = a.norm.length.compareTo(b.norm.length);
      return c != 0 ? c : a.norm.compareTo(b.norm);
    }

    starts.sort(byLength);
    prefixes.sort(byLength);
    contains.sort(byLength);
    final seen = <String>{};
    final out = <XItem>[];
    for (final e in [...starts, ...prefixes, ...contains]) {
      if (!seen.add(e.key.isEmpty ? e.norm : e.key)) continue;
      out.add(e.item);
      if (out.length >= limit) break;
    }
    return out;
  }
}

/// The search screen: an on-screen keyboard on the left, what matches what has been typed so far on
/// the right (and the posters of the best matches). Returns the text to search for, or null.
Future<String?> showSearchPad(
  BuildContext context,
  String initial, {
  Future<List<XItem>>? items,
}) {
  return Navigator.of(context).push<String>(
    MaterialPageRoute(builder: (_) => _SearchPad(initial: initial, items: items)),
  );
}

class _SearchPad extends StatefulWidget {
  const _SearchPad({required this.initial, this.items});
  final String initial;
  final Future<List<XItem>>? items;

  @override
  State<_SearchPad> createState() => _SearchPadState();
}

class _SearchPadState extends State<_SearchPad> {
  late String _text = widget.initial;
  late final TextEditingController _field = TextEditingController(text: widget.initial);
  final SuggestIndex _index = SuggestIndex();
  bool _loading = true;
  List<XItem> _found = const [];
  Timer? _debounce;

  // One focus node per key: 0-35 letters and digits, 36 space, 37 Clear, 38 Delete, 39 Speak.
  final List<FocusNode> _nodes = List.generate(40, (i) => FocusNode(debugLabel: 'key$i'));
  int _col = 0;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_typed);
    final f = widget.items;
    if (f == null) {
      _loading = false;
    } else {
      f.then(_build).catchError((Object _) {
        if (mounted) setState(() => _loading = false);
      });
    }
  }

  /// Fills the index a slice at a time, so typing stays smooth however big the playlist is.
  Future<void> _build(List<XItem> all) async {
    const slice = 1200;
    for (var i = 0; i < all.length; i += slice) {
      if (!mounted) return;
      _index.add(all.sublist(i, math.min(i + slice, all.length)).where(Store.allowed));
      if (i == 0 && _text.trim().isNotEmpty) _refresh();
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    if (!mounted) return;
    _loading = false;
    _refresh();
  }

  void _refresh() {
    final r = _index.suggest(_text);
    if (mounted) setState(() => _found = r);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_typed);
    for (final n in _nodes) {
      n.dispose();
    }
    _debounce?.cancel();
    _field.dispose();
    super.dispose();
  }

  void _set(String v) {
    setState(() => _text = v);
    // The box shows every key at once; the list follows a moment later, after the last key.
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 90), _refresh);
  }

  void _add(String s) => _set(_text + s);
  void _delete() {
    if (_text.isNotEmpty) _set(_text.substring(0, _text.length - 1));
  }

  void _done(String q) => Navigator.of(context).pop(q.trim());

  Future<void> _speak() async {
    final heard = await Voice.listen(prompt: 'Say the name');
    if (heard.isNotEmpty && mounted) _done(voiceQuery(heard.first));
  }

  /// A real keyboard types straight into the box (no focus needed).
  bool _typed(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    if (!mounted || !InputMode.remote || ModalRoute.of(context)?.isCurrent != true) return false;
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      _delete();
      return true;
    }
    final ch = event.character;
    if (ch != null && ch.length == 1 && RegExp(r'[A-Za-z0-9 ]').hasMatch(ch)) {
      _add(ch.toLowerCase());
      return true;
    }
    return false;
  }

  /// The arrows move over the keys by plain grid arithmetic, so the highlight can never get lost.
  /// At the edges the screen's own focus search takes over (towards the suggestions).
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    final left = k == LogicalKeyboardKey.arrowLeft;
    final right = k == LogicalKeyboardKey.arrowRight;
    final up = k == LogicalKeyboardKey.arrowUp;
    final down = k == LogicalKeyboardKey.arrowDown;
    if (!left && !right && !up && !down) return KeyEventResult.ignored;
    final cur = _nodes.indexWhere((n) => n.hasPrimaryFocus);
    if (cur < 0) return KeyEventResult.ignored;
    final lastAction = Voice.canListen ? 39 : 38;
    int? to;
    if (cur < 36) {
      final r = cur ~/ 6, c = cur % 6;
      if (left && c > 0) to = cur - 1;
      if (right && c < 5) to = cur + 1;
      if (up && r > 0) to = cur - 6;
      if (down) {
        if (r < 5) {
          to = cur + 6;
        } else {
          _col = c;
          to = 36;
        }
      }
    } else if (cur == 36) {
      if (up) to = 30 + _col;
      if (down) to = _col < 3 ? 37 : 38;
    } else {
      if (left && cur > 37) to = cur - 1;
      if (right && cur < lastAction) to = cur + 1;
      if (up) to = 36;
    }
    if (to == null) return KeyEventResult.ignored;
    _nodes[to].requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final touch = !InputMode.remote;
    return Scaffold(
      backgroundColor: C.bg,
      body: SafeArea(
        // Only listens to typed keys. It must not take focus itself: as a focus stop of its own it
        // caught the arrow keys and the keyboard lost its highlight.
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _onKey,
          child: LayoutBuilder(builder: (context, box) {
            final wide = box.maxWidth >= 860;
            if (!wide) {
              return Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _box(touch),
                    if (!touch) _keys(),
                    const SizedBox(height: 12),
                    Expanded(child: _suggestions()),
                  ],
                ),
              );
            }
            final posters = box.maxWidth >= 1100;
            return Padding(
              padding: const EdgeInsets.fromLTRB(36, 28, 28, 20),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 420,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [_box(touch), const SizedBox(height: 14), if (!touch) _keys()],
                    ),
                  ),
                  const SizedBox(width: 40),
                  Expanded(child: _suggestions()),
                  if (posters) ...[const SizedBox(width: 20), SizedBox(width: 190, child: _posters())],
                ],
              ),
            );
          }),
        ),
      ),
    );
  }

  Widget _box(bool touch) {
    if (touch) {
      return TextField(
        controller: _field,
        autofocus: true,
        textInputAction: TextInputAction.search,
        onChanged: _set,
        onSubmitted: _done,
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.search_rounded),
          hintText: 'Search',
          suffixIcon: Voice.canListen ? IconButton(icon: const Icon(Icons.mic_rounded, color: C.accent), onPressed: _speak) : null,
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.only(bottom: 10),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0x55FFFFFF), width: 1.5))),
      child: Row(
        children: [
          const Icon(Icons.search_rounded, size: 30),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              _text.isEmpty ? 'Click letter to search' : _text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600, color: _text.isEmpty ? C.dim : C.text),
            ),
          ),
        ],
      ),
    );
  }

  static const _letters = 'abcdefghijklmnopqrstuvwxyz1234567890';

  Widget _keys() {
    Widget key(int n, String label, VoidCallback onTap) => TvFocus(
          focusNode: _nodes[n],
          autofocus: n == 0,
          radius: 8,
          onTap: onTap,
          child: Center(child: Text(label, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700))),
        );
    final rows = <Widget>[];
    for (var r = 0; r < 6; r++) {
      rows.add(Row(children: [
        for (var c = 0; c < 6; c++)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: SizedBox(
                height: 48,
                child: key(r * 6 + c, _letters[r * 6 + c], () => _add(_letters[r * 6 + c])),
              ),
            ),
          ),
      ]));
    }
    return Column(
      children: [
        ...rows,
        Padding(
          padding: const EdgeInsets.all(3),
          child: SizedBox(
            height: 46,
            width: double.infinity,
            child: TvFocus(
              focusNode: _nodes[36],
              radius: 8,
              onTap: () => _add(' '),
              child: const Center(child: Icon(Icons.space_bar_rounded, size: 28)),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: _action(37, Icons.delete_outline_rounded, 'Clear', () => _set(''))),
            const SizedBox(width: 10),
            Expanded(child: _action(38, Icons.backspace_outlined, 'Delete', _delete)),
            if (Voice.canListen) ...[
              const SizedBox(width: 10),
              Expanded(child: _action(39, Icons.mic_rounded, 'Speak', _speak)),
            ],
          ],
        ),
      ],
    );
  }

  Widget _action(int n, IconData icon, String label, VoidCallback onTap) => TvFocus(
        focusNode: _nodes[n],
        radius: 26,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 13),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 20),
              const SizedBox(width: 8),
              Flexible(child: Text(label, maxLines: 1, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
            ],
          ),
        ),
      );

  Widget _suggestions() {
    final typed = _text.trim();
    final recents = typed.isEmpty ? Store.recentSearches : const <String>[];
    final title = typed.isEmpty ? (recents.isEmpty ? 'Suggested' : 'Recent searches') : 'Suggested';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 14, left: 4),
          child: Row(
            children: [
              Text(title, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
              if (typed.isNotEmpty) ...[
                const Spacer(),
                TvFocus(
                  radius: 18,
                  onTap: () => _done(typed),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.search_rounded, size: 18, color: C.accent),
                      const SizedBox(width: 6),
                      Text('Search "$typed"', maxLines: 1, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                    ]),
                  ),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: _loading && typed.isNotEmpty
              ? const Center(child: SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.5)))
              : ListView(
                  children: [
                    for (final q in recents.take(8)) _row(q, Icons.history_rounded, () => _done(q)),
                    for (final i in _found) _row(i.name, null, () => _done(i.name)),
                    if (typed.isNotEmpty && _found.isEmpty && !_loading)
                      const Padding(
                        padding: EdgeInsets.all(8),
                        child: Text('No title starts like this. OK on "Search" looks anywhere in the names.',
                            style: TextStyle(color: C.dim, fontSize: 14, height: 1.4)),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _row(String text, IconData? icon, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: TvFocus(
          radius: 10,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            child: Row(children: [
              if (icon != null) ...[Icon(icon, size: 18, color: C.dim), const SizedBox(width: 10)],
              Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600))),
            ]),
          ),
        ),
      );

  Widget _posters() {
    final shown = _found.where((i) => i.icon.isNotEmpty).take(3).toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    return ListView(
      children: [
        for (final i in shown)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: SizedBox(
              height: math.min(250, 190 * 1.4),
              child: TvFocus(
                onTap: () => _done(i.name),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      NetImage(i.icon, fit: BoxFit.cover, cacheWidth: 260, fallback: Icons.movie_rounded),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(8, 22, 8, 7),
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Color(0xE6000000)]),
                          ),
                          child: Text(i.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, height: 1.2, fontWeight: FontWeight.w600)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
