import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../backend.dart';
import '../engine.dart';
import '../i18n.dart';
import '../start_poster.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import '../xtream.dart';

/// Several live channels on one screen (a match and the news): two side by side, up to four.
/// Only one has sound; OK or a tap gives the sound to another. Menu / long press or the pencil
/// changes the channel in a box.
///
/// Remote: arrows = move between the boxes, OK = sound here, Menu = change channel, Back = close.
class MultiViewScreen extends StatefulWidget {
  const MultiViewScreen({super.key, required this.api, required this.channels, required this.first});

  final Source api;

  /// The channels that can be chosen from (the category on screen).
  final List<XItem> channels;
  final XItem first;

  @override
  State<MultiViewScreen> createState() => _MultiViewScreenState();
}

class _Cell {
  _Cell(this.item, this.engine);
  XItem item;
  MpvEngine engine;
  bool buffering = true;
  final List<StreamSubscription<dynamic>> subs = [];
}

class _MultiViewScreenState extends State<MultiViewScreen> {
  final FocusNode _focus = FocusNode(debugLabel: 'multiview');
  final List<_Cell> _cells = [];
  int _sound = 0;
  int _focused = 0;
  bool _closing = false;

  /// Weak boxes (measured too slow for Picture Enhance) show two channels, others four.
  int get _max => Store.enhanceCap == 0 ? 2 : 4;

  @override
  void initState() {
    super.initState();
    log('screen=multiview');
    _addCell(widget.first);
  }

  Future<void> _addCell(XItem item) async {
    final urls = Backend.playable(widget.api.liveUrlsFor(item, Store.liveFormat));
    if (urls.isEmpty) return;
    final engine = MpvEngine(live: true, direct: false)..compact = true;
    final cell = _Cell(item, engine);
    cell.subs.add(engine.buffering.listen((b) {
      if (mounted && cell.buffering != b) setState(() => cell.buffering = b);
    }));
    cell.subs.add(engine.position.listen((_) {
      if (mounted && cell.buffering) setState(() => cell.buffering = false);
    }));
    setState(() => _cells.add(cell));
    final index = _cells.length - 1;
    _applyVolumes();
    log('multiview add engine=mpv cells=${_cells.length}');
    try {
      await engine.open(urls.first, Duration.zero);
    } catch (_) {}
    if (mounted && index < _cells.length) _applyVolumes();
  }

  void _applyVolumes() {
    for (var i = 0; i < _cells.length; i++) {
      _cells[i].engine.player.setVolume(i == _sound ? 100 : 0).catchError((Object _) {});
    }
  }

  void _giveSound(int i) {
    if (i < 0 || i >= _cells.length) return;
    setState(() {
      _sound = i;
      _focused = i;
    });
    _applyVolumes();
  }

  Future<void> _change(int i) async {
    final picked = await Navigator.of(context)
        .push<XItem>(MaterialPageRoute(builder: (_) => _ChannelPicker(channels: widget.channels)));
    if (picked == null || !mounted) return;
    final urls = Backend.playable(widget.api.liveUrlsFor(picked, Store.liveFormat));
    if (urls.isEmpty) return;
    if (i >= _cells.length) {
      await _addCell(picked);
      return;
    }
    setState(() {
      _cells[i].item = picked;
      _cells[i].buffering = true;
    });
    try {
      await _cells[i].engine.open(urls.first, Duration.zero);
    } catch (_) {}
    _applyVolumes();
  }

  void _remove(int i) {
    if (_cells.length <= 1 || i >= _cells.length) return;
    final cell = _cells.removeAt(i);
    for (final s in cell.subs) {
      s.cancel();
    }
    cell.engine.dispose().catchError((Object _) {});
    setState(() {
      if (_sound > i) {
        _sound--;
      } else if (_sound == i) {
        _sound = 0;
      }
      _focused = _focused.clamp(0, _cells.length - 1);
    });
    _applyVolumes();
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    for (final c in _cells) {
      for (final s in c.subs) {
        s.cancel();
      }
    }
    final engines = [for (final c in _cells) c.engine];
    if (mounted) Navigator.of(context).pop();
    for (final e in engines) {
      e.dispose().catchError((Object _) {});
    }
  }

  @override
  void dispose() {
    if (!_closing) {
      for (final c in _cells) {
        for (final s in c.subs) {
          s.cancel();
        }
        c.engine.dispose().catchError((Object _) {});
      }
    }
    _focus.dispose();
    super.dispose();
  }

  // Slots shown: the channels plus one "add" box while there is room.
  int get _slots => _cells.length < _max ? _cells.length + 1 : _cells.length;

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    final cols = _slots <= 2 ? _slots : 2;
    if (k == LogicalKeyboardKey.arrowRight) {
      if (_focused + 1 < _slots && (_focused % cols) + 1 < cols) setState(() => _focused++);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft) {
      if (_focused % cols > 0) setState(() => _focused--);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown) {
      if (_focused + cols < _slots) setState(() => _focused += cols);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      if (_focused - cols >= 0) setState(() => _focused -= cols);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      if (_focused >= _cells.length) {
        _change(_focused);
      } else {
        _giveSound(_focused);
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.contextMenu || k == LogicalKeyboardKey.keyM) {
      _change(_focused);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.delete || k == LogicalKeyboardKey.backspace) {
      _remove(_focused);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack) {
      _close();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _box(int i) {
    final focused = _focused == i;
    final border = Border.all(color: focused ? C.accent : const Color(0x22FFFFFF), width: focused ? 3 : 1);
    if (i >= _cells.length) {
      return GestureDetector(
        onTap: () {
          setState(() => _focused = i);
          _change(i);
        },
        child: Container(
          decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(10), border: border),
          child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.add_circle_outline_rounded, size: 44, color: C.accent),
              const SizedBox(height: 8),
              Text(t('Add a channel'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      );
    }
    final cell = _cells[i];
    return GestureDetector(
      onTap: () => _giveSound(i),
      onLongPress: () => _change(i),
      child: Container(
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: border, color: Colors.black),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            IgnorePointer(child: ExcludeFocus(child: cell.engine.view(fit: BoxFit.contain, subtitlePad: 8))),
            if (cell.buffering) SoftPulse(key: ValueKey('mv-$i-${cell.item.id}'), size: 34),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 6, 6, 14),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xCC000000), Colors.transparent],
                  ),
                ),
                child: Row(children: [
                  Icon(_sound == i ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                      size: 18, color: _sound == i ? C.accent : Colors.white70),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(cell.item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    tooltip: t('Change channel'),
                    onPressed: () => _change(i),
                    icon: const Icon(Icons.edit_rounded, color: Colors.white70),
                  ),
                  if (_cells.length > 1)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 18,
                      tooltip: t('Remove'),
                      onPressed: () => _remove(i),
                      icon: const Icon(Icons.close_rounded, color: Colors.white70),
                    ),
                ]),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final slots = _slots;
    final cols = slots <= 2 ? slots : 2;
    final rows = (slots / cols).ceil();
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _key,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Column(
                children: [
                  Expanded(
                    child: Column(
                      children: [
                        for (var r = 0; r < rows; r++)
                          Expanded(
                            child: Row(
                              children: [
                                for (var c = 0; c < cols; c++)
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.all(3),
                                      child: r * cols + c < slots ? _box(r * cols + c) : const SizedBox.shrink(),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          t('OK = sound here   Menu = change channel   Back = close'),
                          style: const TextStyle(fontSize: 12.5, color: C.dim),
                        ),
                        const SizedBox(width: 16),
                        TextButton.icon(
                          onPressed: _close,
                          icon: const Icon(Icons.close_rounded, size: 18),
                          label: Text(t('Close')),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Pick a channel from the list, with a search field.
class _ChannelPicker extends StatefulWidget {
  const _ChannelPicker({required this.channels});
  final List<XItem> channels;

  @override
  State<_ChannelPicker> createState() => _ChannelPickerState();
}

class _ChannelPickerState extends State<_ChannelPicker> {
  final TextEditingController _q = TextEditingController();

  @override
  void initState() {
    super.initState();
    _q.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final words = _q.text.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final list = widget.channels
        .where((c) => Store.allowed(c) && words.every((w) => c.name.toLowerCase().contains(w)))
        .take(400)
        .toList();
    return Scaffold(
      appBar: AppBar(title: Text(t('Choose a channel'))),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TvField(controller: _q, label: 'Search', icon: Icons.search_rounded, action: TextInputAction.search),
          ),
          Expanded(
            child: list.isEmpty
                ? Center(child: Text(t('No channel found'), style: const TextStyle(color: C.dim)))
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    itemCount: list.length,
                    itemBuilder: (context, i) => Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: TvFocus(
                        autofocus: i == 0 && words.isEmpty,
                        radius: 10,
                        color: C.card,
                        onTap: () => Navigator.of(context).pop(list[i]),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          child: Row(children: [
                            const Icon(Icons.live_tv_rounded, size: 20, color: C.accent),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(list[i].name,
                                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16)),
                            ),
                          ]),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
