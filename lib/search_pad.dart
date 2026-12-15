import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'input_mode.dart';
import 'store.dart';
import 'theme.dart';
import 'voice.dart';
import 'widgets.dart';
import 'xtream.dart';

/// Lower case, letters and digits only ("Spider-Man" and "spider man" read the same).
String searchNorm(String s) {
  const from = 'àáâãäåèéêëìíîïòóôõöùúûüçñ';
  const to = 'aaaaaaeeeeiiiiooooouuuucn';
  final b = StringBuffer();
  for (final ch in s.toLowerCase().split('')) {
    final k = from.indexOf(ch);
    final c = k >= 0 ? to[k] : ch;
    b.write(RegExp(r'[a-z0-9؀-ۿऀ-ॿ]').hasMatch(c) ? c : ' ');
  }
  return b.toString().replaceAll(RegExp(r' +'), ' ').trim();
}

final _tags = RegExp(r'[\[\(][^\]\)]*[\]\)]');

class _Entry {
  _Entry(this.item)
      : norm = searchNorm(item.name),
        words = searchNorm(item.name).split(' '),
        key = searchNorm(item.name.replaceAll(_tags, ' '));
  final XItem item;
  final String norm;
  final List<String> words;

  /// The name without its "[Hindi]" / "(2020)" tags: one suggestion per film, not one per tag.
  final String key;
  late final String joined = norm.replaceAll(' ', '');
}

/// The titles of a playlist, ready to be asked "what starts like this?" after every key.
class SuggestIndex {
  SuggestIndex(Iterable<XItem> items) : _entries = [for (final i in items) _Entry(i)];
  final List<_Entry> _entries;

  /// Up to [limit] titles for what has been typed so far: names that start with it first, then
  /// names where every typed word starts a word, then names that contain the letters anywhere.
  List<XItem> suggest(String typed, {int limit = 8}) {
    final q = searchNorm(typed);
    if (q.isEmpty) return const [];
    final words = q.split(' ');
    final starts = <_Entry>[], prefixes = <_Entry>[], contains = <_Entry>[];
    const cap = 80;
    for (final e in _entries) {
      if (e.norm.startsWith(q)) {
        if (starts.length < cap) starts.add(e);
        continue;
      }
      if (prefixes.length >= cap && contains.length >= cap) continue;
      if (words.every((w) => e.words.any((n) => n.startsWith(w)))) {
        if (prefixes.length < cap) prefixes.add(e);
      } else if (words.every((w) => e.norm.contains(w) || e.joined.contains(w))) {
        if (contains.length < cap) contains.add(e);
      }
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
  SuggestIndex? _index;
  bool _loading = true;
  List<XItem> _found = const [];

  @override
  void initState() {
    super.initState();
    final f = widget.items;
    if (f == null) {
      _loading = false;
    } else {
      f.then((all) {
        if (!mounted) return;
        setState(() {
          _index = SuggestIndex(all.where(Store.allowed));
          _loading = false;
          _found = _index!.suggest(_text);
        });
      }).catchError((Object _) {
        if (mounted) setState(() => _loading = false);
      });
    }
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _set(String v) {
    setState(() {
      _text = v;
      _found = _index?.suggest(v) ?? const [];
    });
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

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (!InputMode.remote) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      _delete();
      return KeyEventResult.handled;
    }
    final ch = event.character;
    if (ch != null && ch.length == 1 && RegExp(r'[A-Za-z0-9 ]').hasMatch(ch)) {
      _add(ch.toLowerCase());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final touch = !InputMode.remote;
    return Scaffold(
      backgroundColor: C.bg,
      body: SafeArea(
        child: Focus(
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
    Widget key(String label, VoidCallback onTap, {bool first = false}) => TvFocus(
          autofocus: first,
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
                child: key(_letters[r * 6 + c], () => _add(_letters[r * 6 + c]), first: r == 0 && c == 0),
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
              radius: 8,
              onTap: () => _add(' '),
              child: const Center(child: Icon(Icons.space_bar_rounded, size: 28)),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: _action(Icons.delete_outline_rounded, 'Clear', () => _set(''))),
            const SizedBox(width: 10),
            Expanded(child: _action(Icons.backspace_outlined, 'Delete', _delete)),
            if (Voice.canListen) ...[
              const SizedBox(width: 10),
              Expanded(child: _action(Icons.mic_rounded, 'Speak', _speak)),
            ],
          ],
        ),
      ],
    );
  }

  Widget _action(IconData icon, String label, VoidCallback onTap) => TvFocus(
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
