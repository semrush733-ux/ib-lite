import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../i18n.dart';
import '../input_mode.dart';
import '../store.dart';
import '../stream_lang.dart';
import '../streaming.dart';
import '../theme.dart';
import '../widgets.dart';
import '../xtream.dart';
import '../search_pad.dart';
import 'movie.dart';
import 'series.dart';

/// One streaming service box from the home screen: the playlist's movies and series of that
/// service (see streaming.dart for how they are found).
class StreamingScreen extends StatefulWidget {
  const StreamingScreen({super.key, required this.api, required this.service});
  final Source api;
  final StreamingService service;

  @override
  State<StreamingScreen> createState() => _StreamingScreenState();
}

class _StreamingScreenState extends State<StreamingScreen> {
  StreamingFound? _found;
  String? _error;
  XKind _kind = XKind.vod;
  String _query = '';

  // Languages: every title is tagged once after loading (see stream_lang.dart).
  final Map<String, String?> _langOfKey = {};
  final Map<XKind, List<MapEntry<String, int>>> _counts = {};
  String _lang = '';

  @override
  void initState() {
    super.initState();
    log('screen=streaming ${widget.service.id}');
    _lang = Store.streamLang(widget.service.id);
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _found = null;
      _error = null;
    });
    try {
      final found = await StreamingFinder.find(widget.api, widget.service);
      await _tagLanguages(found);
      if (!mounted) return;
      setState(() {
        _found = found;
        if (found.movies.isEmpty && found.series.isNotEmpty) _kind = XKind.series;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = friendlyError(e));
    }
  }

  Future<void> _tagLanguages(StreamingFound found) async {
    final names = <String, String>{};   // 'vod:12' -> the playlist category's name
    for (final kind in const [XKind.vod, XKind.series]) {
      try {
        for (final c in await widget.api.categories(kind)) {
          names['${kind.name}:${c.id}'] = c.name;
        }
      } catch (_) {}
    }
    _langOfKey.clear();
    for (final it in [...found.movies, ...found.series]) {
      _langOfKey['${it.kind.name}:${it.id}'] = languageOf(names['${it.kind.name}:${it.categoryId}'] ?? '', it.name);
    }
    for (final entry in {XKind.vod: found.movies, XKind.series: found.series}.entries) {
      final m = <String, int>{};
      for (final i in entry.value) {
        final l = _langOf(i);
        m[l] = (m[l] ?? 0) + 1;
      }
      final list = m.entries.where((e) => e.key != kOtherLang).toList()..sort((a, b) => b.value.compareTo(a.value));
      if (list.length < 2) {
        _counts[entry.key] = const [];   // one language only: nothing to separate
      } else {
        if ((m[kOtherLang] ?? 0) > 0) list.add(MapEntry(kOtherLang, m[kOtherLang]!));
        _counts[entry.key] = list;
      }
    }
    log('streaming ${widget.service.id} languages: ${_counts[XKind.vod]?.length ?? 0} in movies, ${_counts[XKind.series]?.length ?? 0} in series');
  }

  String _langOf(XItem i) => _langOfKey['${i.kind.name}:${i.id}'] ?? kOtherLang;

  /// The chosen language, when this kind of title has it (else all).
  String _activeLang(XKind kind) => (_counts[kind] ?? const []).any((e) => e.key == _lang) ? _lang : '';

  void _setLang(String lang) {
    setState(() => _lang = lang);
    Store.setStreamLang(widget.service.id, lang);
  }

  Future<void> _search() async {
    final f = _found;
    final q = await showSearchPad(context, _query, items: f == null ? null : Future.value([...f.movies, ...f.series]));
    if (q == null || !mounted) return;   // cancelled: keep what was shown
    setState(() => _query = q);
  }

  List<XItem> _filtered(List<XItem> all, XKind kind) {
    final lang = _activeLang(kind);
    final q = _query.trim().toLowerCase();
    if (lang.isEmpty && q.isEmpty) return all;
    final words = q.isEmpty ? const <String>[] : q.split(RegExp(r'\s+'));
    return [
      for (final i in all)
        if ((lang.isEmpty || _langOf(i) == lang) && words.every(i.name.toLowerCase().contains)) i
    ];
  }

  Future<void> _open(XItem item) async {
    Store.addRecent(item);
    if (item.kind == XKind.series && item.url.isEmpty) {
      await Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => SeriesScreen(api: widget.api, series: item)));
    } else {
      // Movies open on their details page first; "Watch now" there starts the player.
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MovieScreen(api: widget.api, movie: item)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final found = _found;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(26, 16, 26, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (!InputMode.remote)
                    ExcludeFocus(
                      child: IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.arrow_back_rounded, color: C.text),
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ),
                  const Logo(size: 18),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(widget.service.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 20),
                  if (found != null) ...[
                    _tab(t('Movies'), _filtered(found.movies, XKind.vod).length, XKind.vod),
                    const SizedBox(width: 10),
                    _tab(t('Series'), _filtered(found.series, XKind.series).length, XKind.series),
                    const Spacer(),
                    _searchButton(),
                  ],
                ],
              ),
              if (_query.trim().isNotEmpty) _searchBar(),
              if (found != null) _langRow(_kind),
              const SizedBox(height: 14),
              Expanded(child: _body()),
            ],
          ),
        ),
      ),
    );
  }

  /// "All  English  Hindi  Urdu ...": the languages found among this box's titles.
  Widget _langRow(XKind kind) {
    final counts = _counts[kind] ?? const <MapEntry<String, int>>[];
    if (counts.isEmpty) return const SizedBox.shrink();
    final active = _activeLang(kind);
    Widget chip(String label, String value, int n) {
      final on = active == value;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: TvFocus(
          selected: on,
          radius: 18,
          color: C.panel,
          onTap: () => _setLang(value),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Text('$label  ($n)',
                style: TextStyle(fontSize: 13.5, fontWeight: on ? FontWeight.w800 : FontWeight.w600, color: on ? C.text : C.dim)),
          ),
        ),
      );
    }

    final total = kind == XKind.vod ? _found?.movies.length ?? 0 : _found?.series.length ?? 0;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: SizedBox(
        height: 36,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            chip(t('All'), '', total),
            for (final e in counts) chip(e.key == kOtherLang ? t('Other') : e.key, e.key, e.value),
          ],
        ),
      ),
    );
  }

  Widget _searchButton() {
    return TvFocus(
      radius: 22,
      color: C.panel,
      onTap: _search,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: const Icon(Icons.search_rounded, color: C.accent, size: 22),
      ),
    );
  }

  /// Shown while a search is on: what was searched, and a way back to the whole list.
  Widget _searchBar() {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(children: [
        Flexible(
          child: Text('${t('Search')}: ${_query.trim()}',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.dim, fontSize: 14)),
        ),
        const SizedBox(width: 12),
        TvFocus(
          radius: 18,
          color: C.panel,
          onTap: () => setState(() => _query = ''),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.close_rounded, size: 16, color: C.text),
              SizedBox(width: 4),
              Text('Clear', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _tab(String label, int count, XKind kind) {
    final on = _kind == kind;
    return TvFocus(
      autofocus: on,
      selected: on,
      radius: 22,
      color: C.panel,
      onTap: () => setState(() => _kind = kind),
      // Moving over a tab shows it at once.
      onFocus: () {
        if (_kind != kind) setState(() => _kind = kind);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
        child: Text('$label  ($count)',
            style: TextStyle(fontSize: 14.5, fontWeight: on ? FontWeight.w800 : FontWeight.w600, color: on ? C.text : C.dim)),
      ),
    );
  }

  Widget _body() {
    if (_error != null) return ErrorBox(message: _error!, onRetry: _load, autofocus: true);
    final found = _found;
    if (found == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(width: 60, height: 60, child: Loading()),
            const SizedBox(height: 14),
            Text('Looking for ${widget.service.name} titles in your playlist…', style: const TextStyle(color: C.dim)),
          ],
        ),
      );
    }
    final all = _kind == XKind.vod ? found.movies : found.series;
    final items = _filtered(all, _kind);
    if (items.isEmpty && all.isNotEmpty) {
      return Center(child: Text('Nothing found for "${_query.trim()}".', style: const TextStyle(color: C.dim, fontSize: 15)));
    }
    if (items.isEmpty) {
      final what = _kind == XKind.vod ? 'movies' : 'series';
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: Text(
            'No $what of ${widget.service.name} were found in your playlist.\n\n'
            'This box shows the playlist\'s own ${widget.service.name} categories, and the titles of '
            '${widget.service.name} found in your playlist when the website has the film database (TMDB) set up.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: C.dim, fontSize: 15, height: 1.5),
          ),
        ),
      );
    }
    return LayoutBuilder(builder: (context, box) {
      final columns = math.max(2, (box.maxWidth / 140).floor());
      final extent = ((box.maxWidth - (columns - 1) * 10) / columns) * 1.48;
      return GridView.builder(
        key: ValueKey('${_kind.name}|$_query'),
        padding: const EdgeInsets.fromLTRB(2, 2, 2, 24),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisExtent: extent,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
        ),
        itemCount: items.length,
        itemBuilder: (context, i) => _Poster(item: items[i], onTap: () => _open(items[i])),
      );
    });
  }
}

class _Poster extends StatelessWidget {
  const _Poster({required this.item, required this.onTap});
  final XItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TvFocus(
      onTap: onTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(7.5),
        child: Stack(
          fit: StackFit.expand,
          children: [
            NetImage(item.icon, fit: BoxFit.cover, cacheWidth: 220, fallback: Icons.movie_rounded),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(7, 22, 7, 6),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0xE6000000)],
                  ),
                ),
                child: Text(
                  item.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
