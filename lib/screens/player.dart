import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, Uint8List;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../backend.dart' show Backend;
import '../buffer_check.dart';
import '../cast.dart';
import '../pip.dart';
import '../config.dart';
import '../continue_watching.dart';
import '../engine.dart';
import '../enhance.dart';
import '../i18n.dart';
import '../input_mode.dart';
import '../lang.dart';
import '../logbook.dart';
import '../prefetch.dart';
import '../quality.dart';
import '../report.dart';
import '../sleep_timer.dart';
import '../smooth.dart';
import '../start_poster.dart';
import '../store.dart';
import '../subtitle_style.dart';
import '../theme.dart';
import '../voice.dart';
import '../widgets.dart';
import '../xtream.dart';
import '../warmup.dart';
import '../window_mode.dart';
import 'cast_dialog.dart';
import 'guide.dart';

/// One thing the player can show. [urls] are tried in order (live channels
/// have a second stream format as a fallback).
class PlayEntry {
  const PlayEntry({
    required this.title,
    required this.urls,
    this.subtitle = '',
    this.resumeKey,
    this.epgId,
    this.logo = '',
    this.item,
    this.episode,
    this.series,
  });

  final String title;
  final String subtitle;
  final List<String> urls;
  final String? resumeKey;
  final String? epgId;
  final String logo;
  final XItem? item;

  /// An episode of a series (for Continue Watching): the episode and its series.
  final XEpisode? episode;
  final XItem? series;
}

/// Live channels as the player gets them.
List<PlayEntry> liveEntries(Source api, List<XItem> items) {
  final format = Store.liveFormat;
  return [
    for (final i in items)
      PlayEntry(
        title: i.name,
        urls: api.liveUrlsFor(i, format),
        // Xtream channels use their stream id; playlist channels use the tvg-id from the M3U.
        epgId: i.url.isEmpty ? i.id : (i.epgId.isEmpty ? null : i.epgId),
        logo: i.icon,
        item: i,
      ),
  ];
}

String formatTime(Duration d) {
  final s = d.inSeconds < 0 ? 0 : d.inSeconds;
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '$m:${two(sec)}';
}

String formatClock(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// "ts", "m3u8", "mp4"... or "stream" when the address has no file ending.
String formatOfUrl(String url) {
  var path = url;
  final q = path.indexOf('?');
  if (q >= 0) path = path.substring(0, q);
  final slash = path.lastIndexOf('/');
  final dot = path.lastIndexOf('.');
  return dot > slash ? path.substring(dot + 1).toLowerCase() : 'stream';
}

const _fits = [BoxFit.contain, BoxFit.cover, BoxFit.fill];
const _fitNames = ['Fit', 'Fill', 'Stretch'];
const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/// Full-screen player.
///
/// Remote:  Live TV - Up / Down = channel, OK = info, Left = channel list, Right / Menu = audio and
///          subtitles, hold OK = favourite.  Movies - OK = pause, Left / Right = jump, Down / Menu =
///          audio, subtitles and speed.
/// Touch:   tap = show controls; back, play / pause, 10 s back / forward, drag the bar, buttons for
///          channels, audio and subtitles, speed and picture size.
///
/// Playback runs on libmpv (the engine behind mpv-style players), which copes with the MPEG-TS and
/// HLS streams IPTV servers send and with every common audio format. A stream that drops is
/// reconnected automatically.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.api,
    required this.entries,
    required this.index,
    required this.live,
    this.adopt,
    this.handBack,
  });

  final Source api;
  final List<PlayEntry> entries;
  final int index;
  final bool live;
  /// An engine already playing entries[index] (the Live TV preview): full screen carries on with
  /// it, no reload. The player owns it from then on.
  final PlaybackEngine? adopt;
  /// Live, opened from the preview: on the way back the channel playing here goes on playing in
  /// the preview (no stop, no reload). Gets the engine and the channel (index in [entries]).
  final void Function(PlaybackEngine engine, int index)? handBack;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> with WidgetsBindingObserver implements VoiceTarget {
  static const _device = MethodChannel('b1g/device');
  static const _maxFails = 8;

  /// The automatic change of picture mode is tried once per app start, never back and forth.
  static bool _autoDirectTried = false;

  // A fresh engine is created for every stream that is opened and the old one is closed first:
  // an IPTV account usually allows a single connection, and a clean start is the most reliable.
  PlaybackEngine? _engine;
  // "exo" or "mpv" for this screen: starts with the customer's choice and switches once
  // to the other engine by itself when a stream will not play.
  String _engineName = 'mpv';
  bool _engineSwitched = false;
  Future<void>? _closing;
  final List<StreamSubscription<dynamic>> _subs = [];
  Duration _wantStart = Duration.zero;
  bool _direct = false; // picture mode of the engine that is open now
  bool _pictureFailed = false;
  // Holds the remote while the button bar is hidden. Left / Right on the bar must only move
  // between the buttons: without skipTraversal this screen-sized node counted as "the nearest
  // thing to the right" of a button left of the middle, and the bar lost the remote.
  final FocusNode _focus = FocusNode(debugLabel: 'player', skipTraversal: true);
  final FocusNode _mainButton = FocusNode(debugLabel: 'player-main-button');
  // Movies: the time bar above the buttons. Up from the buttons lands here, Left / Right jump.
  // skipTraversal keeps it out of the button-by-button Left / Right of the bar.
  final FocusNode _timelineNode = FocusNode(debugLabel: 'player-timeline', skipTraversal: true);
  String _buttonLabel = '';
  String _videoSize = '';

  late int _index;
  int _generation = 0;
  int _urlIndex = 0;
  int _fails = 0;
  String? _status = 'Loading…';
  String _lastError = '';
  bool _dead = false;
  bool _suspended = false;
  bool _childOpen = false; // a catch-up recording plays on its own screen above this one
  bool _hints = false; // the first-time tips are on screen
  Timer? _hintTimer;
  bool _pip = false; // the screen is a small Picture-in-Picture window
  bool _pipOk = false; // this device offers Picture-in-Picture
  bool _accepting = false; // false while switching streams: late events of the old one are ignored
  bool _ready = false;
  bool _playedThisUrl = false;
  bool _userPaused = false;
  bool _buffering = false;
  bool _overlay = true;
  bool _scrubbing = false;
  bool _panelOpen = false;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration? _firstPosition;
  Duration _lastPosition = Duration.zero; // last known good position, for resume / reconnect
  DateTime _lastProgress = DateTime.now();
  DateTime _openedAt = DateTime.now();
  DateTime? _errorAt;
  DateTime _errorLoggedAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastSavedSecond = -1;
  int _lastLoggedSecond = -1;
  int _shownSecond = -1;

  int? _zapTarget;
  // Live: the channel watched before this one (the "Last channel" jump goes back to it).
  int? _prevIndex;
  Duration? _seekTarget;
  int _seekPresses = 0;
  bool _okDown = false;
  bool _okLong = false;

  List<AudioTrack> _audioTracks = const [];
  List<SubtitleTrack> _subtitleTracks = const [];
  List<VideoTrack> _videoTracks = const [];
  String _videoId = 'auto';
  int _videoHeight = 0;
  String _audioId = '';
  String _subtitleId = 'no';
  bool _tracksApplied = false;
  int _fit = 0;
  double _speed = 1.0;

  List<XEpg> _epg = const [];

  Timer? _hideTimer;
  Timer? _watchdog;
  Timer? _zapTimer;
  Timer? _seekTimer;
  Timer? _retryTimer;
  Timer? _epgTimer;
  Timer? _enhanceTimer;
  Timer? _voiceTimer;
  // Picture Enhance watch: skipped pictures since the last look, and how many looks in a row
  // were heavy. The key of the open stream (to remember streams ExoPlayer has no sound for).
  int _dropBase = -1;
  int _heavyTicks = 0;
  bool _sawFirstFrame = false;
  bool _pictureActed = false;
  bool _vlcTried = false;
  DateTime _readyAt = DateTime.now();
  String _streamKey = '';
  // Reconnects keep the last picture on screen (instead of black) until the stream is back;
  // zapping and reconnects reuse the ExoPlayer engine when they can (quicker start).
  bool _reuseNext = false;
  bool _holdPicture = false;
  Uint8List? _heldPicture;

  PlayEntry get _entry => widget.entries[_index];

  @override
  void initState() {
    super.initState();
    Playback.open++;
    Warmup.stopFilm(); // the film's head start must not hold a second connection
    _index = widget.index < 0 || widget.index >= widget.entries.length ? 0 : widget.index;
    _noteLastChannel();
    _resetEngine();
    WidgetsBinding.instance.addObserver(this);
    _keepScreenOn(true);
    Pip.active.addListener(_pipChanged);
    Pip.supported().then((ok) {
      if (!mounted) return;
      _pipOk = ok;
      if (ok) Pip.arm(Store.autoPip);
      setState(() {});
    });
    // First time in the player: three short tips, once.
    if (!Store.hintsSeen) {
      _hintTimer = Timer(const Duration(seconds: 4), () {
        if (mounted && _ready && !_dead && !_pip) setState(() => _hints = true);
      });
    }
    // Windows: a video covers the whole screen, also when the viewer chose a window (F11).
    unawaited(WindowMode.playerOpened());
    _watchdog = Timer.periodic(const Duration(seconds: 2), (_) => _checkHealth());
    _enhanceTimer = Timer.periodic(const Duration(seconds: 3), (_) => _watchEnhance());
    // Alexa / the Google Assistant: "pause", "next", "rewind 30 seconds"... go to this player.
    Voice.attach(this);
    _voiceTimer = Timer.periodic(const Duration(seconds: 10), (_) => _voiceState());
    final adopt = widget.adopt;
    if (adopt != null) {
      _adoptEngine(adopt);
    } else {
      _open();
    }
    _scheduleEpg();
  }

  /// The preview's engine goes on playing here: no reconnect, no "Loading".
  bool _adopting = false;

  void _adoptEngine(PlaybackEngine engine) {
    _generation++;
    _engineName = engine.name;
    _direct = engine is MpvEngine && engine.direct;
    _streamKey = _entry.urls.isEmpty ? '' : _entry.urls.first;
    _engine = engine;
    _attach(engine);
    _adopting = true;
    _ready = false;
    _openedAt = DateTime.now();
    _lastProgress = DateTime.now();
    _status = null;
    _accepting = true;
    _readTracks(engine.tracksNow);
    final first = _entry.urls.isEmpty ? '' : _entry.urls.first;
    LastStream.opened(
        title: _entry.title,
        kind: widget.live ? 'live' : 'film',
        url: first,
        format: formatOfUrl(first),
        engine: engine.name,
        retry: false);
    LastStream.playing('', engine.name);
    WidgetsBinding.instance.addPostFrameCallback((_) => _voiceState());
    if (!widget.live) {
      // A film preloaded on its page (paused): it starts now.
      engine.play();
      log('player starts the preloaded film (engine=${engine.name})');
      return;
    }
    log('full screen carries on the preview (engine=${engine.name})');
  }

  /// Starts a fresh engine of the kind chosen for this screen and listens to it.
  Future<PlaybackEngine> _createEngine() async {
    _direct = Store.videoMode == 'direct';
    _pictureFailed = false;
    PlaybackEngine engine;
    // This stream's sound did not play on ExoPlayer before: straight to MPV.
    if (_engineName == 'exo' && _streamKey.isNotEmpty && Store.exoNoSound.contains(_streamKey)) {
      _engineName = 'mpv';
      _engineSwitched = true;
    }
    // Only VLC could play this stream before: straight to VLC.
    if (VlcEngine.available && _streamKey.isNotEmpty && Store.vlcStreams.contains(_streamKey)) {
      _engineName = 'vlc';
      _engineSwitched = true;
      _vlcTried = true;
    }
    final buf = Smooth.profileFor(_streamKey, live: widget.live);
    if (_engineName == 'vlc' && VlcEngine.available) {
      try {
        engine = await VlcEngine.create(live: widget.live, cacheMs: buf.startMs < 1500 ? 1500 : buf.startMs);
      } catch (e) {
        log('vlc could not start: ${e.runtimeType}');
        _engineName = 'mpv';
        engine = MpvEngine(live: widget.live, direct: _direct)..pauseWait = buf.mpvWait;
      }
    } else if (_engineName == 'exo' && ExoEngine.available) {
      try {
        engine = await ExoEngine.create(live: widget.live, startMs: buf.startMs, rebufMs: buf.rebufMs);
      } catch (e) {
        // ExoPlayer could not start on this device: MPV plays instead.
        log('exo could not start: ${e.runtimeType}');
        _engineName = 'mpv';
        _engineSwitched = true;
        engine = MpvEngine(live: widget.live, direct: _direct)..pauseWait = buf.mpvWait;
      }
    } else {
      engine = MpvEngine(live: widget.live, direct: _direct)..pauseWait = buf.mpvWait;
    }
    _engine = engine;
    engine.enhanceLevel = engine.canEnhance ? await EnhanceLevel.start() : 0;
    _attach(engine);
    return engine;
  }

  /// Listens to an engine (a new one, or the preview's taken over).
  void _attach(PlaybackEngine engine) {
    _subs.add(engine.firstFrame.listen((_) => _sawFirstFrame = true));
    _subs.add(engine.enhanceFailed.listen((_) {
      log('picture enhance could not start on this device: off');
      Store.setEnhanceCap(0);
    }));
    _subs.add(engine.soundUnsupported.listen((mime) {
      if (!_accepting || !identical(engine, _engine)) return;
      log('exo cannot play this sound ($mime): moving the stream to mpv');
      if (_streamKey.isNotEmpty) Store.addExoNoSound(_streamKey);
      if (_engineSwitched) return;
      _engineSwitched = true;
      _engineName = 'mpv';
      if (mounted) setState(() => _status = 'Loading sound…');
      _reopenHere();
    }));
    _subs.add(engine.position.listen(_onPosition));
    _subs.add(engine.duration.listen((d) {
      if (_accepting) _duration = d;
    }));
    _subs.add(engine.buffering.listen((b) {
      if (b == _buffering) return;
      _buffering = b;
      _noteStall(b);
      if (mounted) setState(() {});
      _voiceState();
    }));
    _subs.add(engine.completed.listen((done) {
      if (done) _onCompleted();
    }));
    _subs.add(engine.tracks.listen((tracks) {
      if (_accepting) _readTracks(tracks);
    }));
    _subs.add(engine.messages.listen((m) {
      _noteError(m.text, m.error);
      // ExoPlayer stops on an error (mpv carries on and reports hiccups): try again at once.
      if (m.error && engine is ExoEngine && _accepting && identical(engine, _engine)) _failed();
    }));
  }

  /// Closes the engine (and with it the connection to the server). Waits for a
  /// close that is still running, so two streams are never open at once.
  Future<void> _closePlayer() async {
    final engine = _engine;
    if (engine != null) {
      _engine = null;
      for (final s in _subs) {
        s.cancel();
      }
      _subs.clear();
      final previous = _closing;
      final mine = engine.dispose().catchError((Object _) {});
      // Keep waiting for an earlier close too, so two streams are never open at once.
      _closing = previous == null ? mine : Future.wait<void>([previous, mine]).then((_) {});
    }
    final closing = _closing;
    if (closing != null) {
      // Never wait for ever: a stuck engine must not block the next stream.
      await closing.timeout(const Duration(seconds: 4), onTimeout: () {
        log('engine close timed out');
      });
    }
  }

  @override
  void dispose() {
    Playback.open = (Playback.open - 1).clamp(0, 99).toInt();
    Playback.busy = false;
    WidgetsBinding.instance.removeObserver(this);
    // Only a stream that is playing fine goes back to the preview (not one that is reconnecting).
    final healthy = _accepting && (_ready || _adopting) && !_dead && _retryTimer?.isActive != true;
    _generation++;
    _accepting = false;
    for (final t in [_hideTimer, _watchdog, _zapTimer, _seekTimer, _retryTimer, _epgTimer, _enhanceTimer, _voiceTimer]) {
      t?.cancel();
    }
    Voice.detach(this);
    _saveResume();
    final back = widget.handBack;
    final keep = _engine;
    if (back != null && widget.live && keep != null && !kIsWeb && healthy) {
      // Back to the preview: the same stream carries on there.
      _engine = null;
      for (final s in _subs) {
        s.cancel();
      }
      _subs.clear();
      final index = _index;
      log('full screen hands the channel back to the preview');
      Future<void>.microtask(() => back(keep, index));
    } else {
      _closePlayer();
    }
    log('player closed');
    LastStream.closed();
    _hintTimer?.cancel();
    Pip.active.removeListener(_pipChanged);
    Pip.arm(false);
    _keepScreenOn(false);
    unawaited(WindowMode.playerClosed());
    if (_fpsApplied > 0) {
      _device.invokeMethod<void>('resetFrameRate').catchError((Object _) {});
    }
    _mainButton.dispose();
    _timelineNode.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Frame rate matching: a few seconds after a video starts, the TV's screen is set to a
  /// refresh rate that fits it (50 Hz for 25/50 fps). Only when the rate changes, so zapping
  /// between channels of the same kind never blinks the screen.
  double _fpsApplied = 0;
  double _fpsAskedFor = 0;

  Future<void> _matchFrameRate() async {
    if (kIsWeb || !Store.matchFrameRate) return;
    final e = _engine;
    if (e == null) return;
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!identical(e, _engine) || !_ready || !mounted) return;
    final fps = await e.fps();
    if (fps < 20 || fps > 121) return;
    if ((fps - _fpsAskedFor).abs() < 0.05) return;
    _fpsAskedFor = fps;
    try {
      final rate = await _device.invokeMethod<double>('matchFrameRate', fps);
      if (rate != null && rate > 0) {
        _fpsApplied = rate;
        log('frame rate match: ${fps.toStringAsFixed(2)} fps -> ${rate.toStringAsFixed(2)} Hz');
      }
    } catch (_) {}
  }

  void _dismissHints() {
    _hintTimer?.cancel();
    Store.setHintsSeen(true);
    if (mounted && _hints) setState(() => _hints = false);
  }

  void _pipChanged() {
    if (!mounted) return;
    setState(() {
      _pip = Pip.active.value;
      if (_pip) _overlay = false;
    });
  }

  Future<void> _enterPip() async {
    if (!await Pip.enter()) {
      _toast(t('Picture-in-Picture is not available on this device.'));
    }
  }

  /// Cast to TV: the TV opens the stream itself, so this player lets go of it first (an account
  /// usually allows one connection) and closes once the TV has taken it.
  Future<void> _cast() async {
    final urls = _entry.urls;
    if (urls.isEmpty || kIsWeb) return;
    var released = false;
    _childOpen = true;
    final ok = await castToTv(context, title: _entry.title, url: urls.first, beforeSend: () async {
      released = true;
      _accepting = false;
      _generation++;
      _retryTimer?.cancel();
      _saveResume();
      await _closePlayer();
    });
    _childOpen = false;
    if (!mounted) return;
    if (ok) {
      _close();
    } else if (released) {
      _fails = 0;
      _open(startAt: widget.live ? null : _lastPosition);
    }
  }

  Future<void> _keepScreenOn(bool on) async {
    try {
      await _device.invokeMethod<void>('keepScreenOn', on);
    } catch (_) {}
  }

  // An IPTV account usually allows one connection: release the stream as soon
  // as the app goes to the background and reconnect when it comes back.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_childOpen) return;
    // Picture-in-Picture: the video goes on in the small window, the stream stays open.
    if (Pip.active.value) return;
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      if (_suspended) return;
      _suspended = true;
      _accepting = false;
      _generation++;
      _retryTimer?.cancel();
      _saveResume();
      _closePlayer();
      Voice.idle();
      log('player suspended');
    } else if (state == AppLifecycleState.resumed && _suspended) {
      _suspended = false;
      _fails = 0;
      _open(startAt: widget.live ? null : _lastPosition);
    }
  }

  // ---------------------------------------------------------------- playback

  Future<void> _open({Duration? startAt}) async {
    final generation = ++_generation;
    _retryTimer?.cancel();
    _accepting = false;
    final entry = _entry;
    final urls = entry.urls;
    // In a browser: HLS addresses through the website relay (see Backend.playable).
    final playable = Backend.playable(urls);
    final pick = _urlIndex % playable.length;
    final raw = kIsWeb ? urls[pick % urls.length] : urls[pick];
    final format = kIsWeb ? 'm3u8' : formatOfUrl(raw);
    final url = playable[pick];
    _streamKey = raw;
    _cleanCounted = false;
    _sawFirstFrame = false;
    _pictureActed = false;
    _dropBase = -1;
    _heavyTicks = 0;

    var start = startAt ?? Duration.zero;
    if (startAt == null && !widget.live && entry.resumeKey != null) {
      final saved = Store.resume(entry.resumeKey!);
      if (saved > 30) start = Duration(seconds: saved);
    }
    if (widget.live) start = Duration.zero;

    _ready = false;
    _buffering = false;
    _errorAt = null;
    _firstPosition = null;
    _position = start;
    _duration = Duration.zero;
    _seekTarget = null;
    _tracksApplied = false;
    _audioTracks = const [];
    _subtitleTracks = const [];
    _videoTracks = const [];
    _videoId = 'auto';
    _videoHeight = 0;
    _audioId = '';
    _subtitleId = 'no';
    _lastLoggedSecond = -1;
    if (mounted) {
      setState(() {
        _dead = false;
        _status = _fails == 0 ? 'Loading…' : 'Reconnecting…';
      });
    }
    _wantStart = start;
    log('open index=$_index format=$format try=$_fails engine=$_engineName');
    LastStream.opened(
      title: entry.title,
      kind: widget.live
          ? 'live'
          : (entry.episode != null ? 'episode' : (entry.resumeKey == null ? 'catch-up' : 'film')),
      url: raw,
      format: format,
      engine: _engineName,
      retry: _fails > 0,
    );
    try {
      // This stream's sound did not play on ExoPlayer before: it goes to MPV.
      if (_engineName == 'exo' && Store.exoNoSound.contains(_streamKey)) {
        _engineName = 'mpv';
        _engineSwitched = true;
      }
      final current = _engine;
      final reuse = _reuseNext && current != null && current.reusable && current.name == _engineName;
      _reuseNext = false;
      PlaybackEngine engine;
      if (reuse) {
        // Same engine (ExoPlayer) for the next channel or a reconnect: the old stream is let go
        // by the new address, the picture surface stays, start-up is skipped.
        engine = current;
        _pictureFailed = false;
        engine.enhanceLevel = engine.canEnhance ? await EnhanceLevel.start() : 0;
        if (generation != _generation || !mounted) return;
      } else {
        // The old engine is closed completely before the new one starts: most accounts allow a
        // single connection, and one engine at a time is what has proved reliable on TV boxes.
        await _closePlayer();
        if (generation != _generation || !mounted) return;
        engine = await _createEngine();
        if (generation != _generation || !mounted) {
          if (identical(engine, _engine)) {
            await _closePlayer();
          } else {
            // A newer open made its own engine meanwhile: this one is not used, close it.
            await engine.dispose().catchError((Object _) {});
          }
          return;
        }
        setState(() {}); // show the new engine's picture surface
      }
      await engine.open(url, start);
      if (_speed != 1.0) await engine.setRate(_speed);
    } catch (e) {
      log('open failed: ${e.runtimeType}');
      if (generation != _generation || !mounted) return;
      _openedAt = DateTime.now();
      _failed();
      return;
    }
    if (generation != _generation || !mounted) return;
    _openedAt = DateTime.now();
    _lastProgress = DateTime.now();
    _userPaused = false;
    _accepting = true;
  }

  void _onPosition(Duration p) {
    if (!_accepting) return;
    final first = _firstPosition ??= p;
    if (p != _position) _lastProgress = DateTime.now();
    _position = p;
    if (!_ready) {
      // "Ready" = the picture is really moving, not just "the address opened".
      if ((p - first).inMilliseconds.abs() < 120) return;
      _markReady();
    }
    _lastPosition = p;
    final now = DateTime.now();
    // Live streams count from an arbitrary clock; log the time since tuning in.
    final second = widget.live ? (p - first).inSeconds : p.inSeconds;
    if (second != _lastLoggedSecond && second % 5 == 0) {
      _lastLoggedSecond = second;
      log('playing index=$_index pos=$second');
    }
    if (now.difference(_openedAt) > const Duration(seconds: 8)) {
      // Playing for a while: this stream works, forget earlier failures.
      _fails = 0;
      _noteCleanRun();
      if (widget.live && !kIsWeb) {
        final url = _entry.urls[_urlIndex % _entry.urls.length];
        Store.setLiveFormat(formatOfUrl(url) == 'm3u8' ? 'm3u8' : 'ts');
      }
    }
    if (!widget.live && (second - _lastSavedSecond).abs() >= 10) {
      _lastSavedSecond = second;
      _saveResume();
    }
    if (_overlay && second != _shownSecond && mounted) {
      _shownSecond = second;
      setState(() {});
    }
  }

  // Smart buffer learning: a stop while watching counts against the server (once in 30 s),
  // ten minutes without a stop count for it (once per video).
  DateTime _lastStallAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _cleanCounted = false;

  void _noteStall(bool buffering) {
    if (!buffering || !_ready || !_accepting || _userPaused || _scrubbing || _streamKey.isEmpty) return;
    final now = DateTime.now();
    if (now.difference(_readyAt) < const Duration(seconds: 5)) return;
    if (now.difference(_lastStallAt) < const Duration(seconds: 30)) return;
    _lastStallAt = now;
    Smooth.stalled(_streamKey);
    log('stall: buffer score now ${Smooth.score(_streamKey)}');
    _qualityGuard();
  }

  void _noteCleanRun() {
    if (_cleanCounted || !_ready || _streamKey.isEmpty) return;
    final now = DateTime.now();
    if (now.difference(_readyAt) < const Duration(minutes: 10)) return;
    if (now.difference(_lastStallAt) < const Duration(minutes: 10)) return;
    _cleanCounted = true;
    Smooth.cleanRun(_streamKey);
  }

  void _markReady() {
    final wasAdopted = _adopting;
    _ready = true;
    _adopting = false;
    _readyAt = DateTime.now();
    _holdPicture = false;
    _heldPicture = null;
    _playedThisUrl = true;
    final player = _engine;
    if (player == null) return;
    if (_duration <= Duration.zero) _duration = player.durationNow;
    _readTracks(player.tracksNow);
    // Resume: if the engine did not start at the saved place, jump there now.
    if (!widget.live && _wantStart > Duration.zero && _position < _wantStart - const Duration(seconds: 5)) {
      log('resume by seeking to ${_wantStart.inSeconds}');
      player.seek(_wantStart);
    }
    final url = _entry.urls[_urlIndex % _entry.urls.length];
    final w = player.width;
    final h = player.height;
    _videoSize = w > 0 && h > 0 ? '$w x $h' : '';
    _videoHeight = h;
    log('ready index=$_index format=${formatOfUrl(url)} video=${w}x$h mode=${_direct ? 'direct' : 'gpu'} engine=$_engineName');
    LastStream.playing(_videoSize, _engineName);
    if (_engineName == 'vlc' && _streamKey.isNotEmpty) Store.addVlcStream(_streamKey);
    if (widget.live && !kIsWeb) {
      // How long this format took to show the picture (not counted when the preview handed over
      // a stream that was already playing).
      if (!wasAdopted) {
        final ms = DateTime.now().difference(_openedAt).inMilliseconds;
        Store.noteFormat(Smooth.hostOf(url), formatOfUrl(url), ms);
        log('start ms=$ms');
      }
    }
    _applyPreferredTracks();
    _matchFrameRate();
    // Windows: which way the video is decoded (the video chip, or the processor); see MpvEngine.
    if (player is MpvEngine) {
      unawaited(player.checkDecoder().then((line) {
        if (line.isNotEmpty) log(line);
      }));
    }
    if (mounted) setState(() => _status = null);
    _showOverlay();
    _voiceState();
  }

  static final _address = RegExp(r'[a-z]+://\S+');
  static final _pictureError = RegExp(r'video_out|VO window|suitable GPU context', caseSensitive: false);
  static final _fatal = RegExp(
      r'failed to open|loading failed|failed to recognize|unrecognized file format|http error|server returned|'
      r'connection refused|connection timed out|could not resolve|failed to resolve|no route to host|invalid data found',
      caseSensitive: false);

  /// The engine also reports harmless hiccups (a damaged frame at the start
  /// of a live stream, for example), so a message alone never stops playback.
  /// Only a message that means "cannot open", followed by no picture, counts
  /// as a failure - see [_checkHealth].
  void _noteError(String raw, bool isError) {
    // Stream addresses contain the username and password: never show or log them.
    final text = raw.replaceAll(_address, '[address]');
    final short = text.length > 160 ? text.substring(0, 160) : text;
    if (!isError) {
      if (kVerbose) log('mpv: $short');
      return;
    }
    _lastError = text;
    LastStream.noteError(text);
    final now = DateTime.now();
    if (kVerbose || now.difference(_errorLoggedAt) > const Duration(seconds: 1)) {
      _errorLoggedAt = now;
      log('engine: $short');
    }
    if (_pictureError.hasMatch(text)) _pictureFailed = true;
    if (_accepting && !_ready && _fatal.hasMatch(text)) _errorAt ??= DateTime.now();
  }

  /// A live stream that "ends" has dropped; a movie that ends is finished.
  void _onCompleted() {
    if (!_accepting) return;
    if (widget.live || !_ready) {
      log('stream ended, reconnecting');
      _failed(countsAsFailure: !_ready || DateTime.now().difference(_openedAt) < const Duration(seconds: 8));
      return;
    }
    final key = _entry.resumeKey;
    if (key != null) Store.setResume(key, 0);
    try {
      ContinueWatching.finished(_entry, next: _nextEntry);
    } catch (_) {}
    _lastPosition = Duration.zero;
    if (_index < widget.entries.length - 1) {
      _index++;
      _resetEngine();
      _urlIndex = 0;
      _fails = 0;
      _playedThisUrl = false;
      _open();
    } else {
      _accepting = false;
      _close();
    }
  }

  /// Moves this video to the other player, once per video. False when that was done already.
  bool _switchEngine() {
    if (!ExoEngine.available) return false;
    if (_engineSwitched) {
      // ExoPlayer and MPV both had their turn: VLC is the last one to try, once.
      if (_vlcTried || _engineName == 'vlc' || !VlcEngine.available) return false;
      _vlcTried = true;
      _engineName = 'vlc';
    } else {
      _engineSwitched = true;
      _engineName = _engineName == 'exo' ? 'mpv' : 'exo';
    }
    log('switching engine to $_engineName');
    _fails = 0;
    _urlIndex = 0;
    _playedThisUrl = false;
    setState(() => _status = 'Trying the other player…');
    _retryTimer?.cancel();
    _retryTimer = Timer(const Duration(milliseconds: 600), () {
      if (mounted && !_suspended) _open(startAt: widget.live ? null : _lastPosition);
    });
    return true;
  }

  /// Every new video (next channel, next episode) starts on the customer's player again,
  /// even when the previous one had to move to the other player.
  void _resetEngine() {
    _engineName = ExoEngine.available ? (widget.live ? Store.liveEngine : Store.engine) : 'mpv';
    _engineSwitched = false;
    _vlcTried = false;
  }

  void _failed({bool countsAsFailure = true}) {
    _accepting = false;
    _generation++;
    final engine = _engine;
    final wasPlaying = _ready;
    // The picture that was on screen stays there while reconnecting (no black screen).
    _holdPicture = wasPlaying;
    if (engine != null && engine.reusable && !_suspended) {
      engine.stop(); // frees the connection, keeps the engine and its last picture
      _reuseNext = true;
    } else {
      _reuseNext = false;
      if (wasPlaying && engine != null) {
        // MPV: keep a still of the last picture, then close (frees the connection).
        _heldPicture = null;
        engine.snapshot().then((img) {
          if (mounted && _holdPicture && !_ready && img != null) setState(() => _heldPicture = img);
        }).whenComplete(() {
          if (identical(engine, _engine)) _closePlayer();
        });
      } else {
        _closePlayer(); // frees the connection before the next attempt
      }
    }
    if (!mounted || _suspended) return;
    if (countsAsFailure) {
      _fails++;
      // A format that never played is swapped for the other one at once; a
      // stream that did play and then dropped gets a second chance first.
      if (_entry.urls.length > 1 && (!_playedThisUrl || _fails % 2 == 0)) {
        if (!_playedThisUrl && widget.live) {
          // This format did not play here: remember it as slow for this server.
          final bad = _entry.urls[_urlIndex % _entry.urls.length];
          Store.noteFormat(Smooth.hostOf(bad), formatOfUrl(bad), 15000);
        }
        _urlIndex++;
        _playedThisUrl = false;
      }
    }
    // The first player could not start this video at all (every address tried): hand it to the
    // other player straight away instead of retrying, so the picture comes quickly.
    if (_fails >= 3 && !_playedThisUrl && _switchEngine()) return;
    if (_fails > _maxFails) {
      log('gave up index=$_index');
      // This engine gave up: let the other engine try once before showing the error.
      if (_switchEngine()) return;
      if (!_focus.hasPrimaryFocus) _focus.requestFocus();
      LastStream.failed(_lastError);
      WidgetsBinding.instance.addPostFrameCallback((_) => _voiceState());
      setState(() {
        _holdPicture = false;
        _heldPicture = null;
        _dead = true;
        _status = widget.live ? 'This channel is not available right now.' : 'This video cannot be played right now.';
      });
      _showOverlay();
      return;
    }
    // Give the server a moment to notice the old connection is gone.
    final wait = !countsAsFailure || _fails <= 2 ? 2 : (_fails <= 5 ? 3 : 6);
    setState(() => _status = 'Reconnecting…');
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(seconds: wait), () {
      if (mounted && !_suspended) _open(startAt: widget.live ? null : _lastPosition);
    });
  }

  /// Runs every two seconds: nothing on screen for too long means reconnect.
  /// Sound plays but the screen stays black (a picture format this device's decoder cannot show):
  /// after a few seconds the video moves to the other player by itself, once, and the device
  /// remembers it for that stream. Audio-only streams (radio) have no video and are left alone.
  void _watchPicture(DateTime now) {
    final e = _engine;
    if (e == null || _pictureActed || !_ready || _userPaused || _buffering || _scrubbing || _status != null) return;
    if (!e.playing || now.difference(_readyAt) < const Duration(seconds: 7)) return;
    final hasVideo = e.width > 0 || e.tracksNow.video.isNotEmpty;
    if (!hasVideo) return;
    if (e is ExoEngine) {
      if (_sawFirstFrame || _engineSwitched) return;
      _pictureActed = true;
      log('sound plays but no picture on exo: moving the stream to mpv');
      if (_streamKey.isNotEmpty) Store.addExoNoSound(_streamKey);
      _engineSwitched = true;
      _engineName = 'mpv';
      setState(() => _status = 'Fixing the picture…');
      _reopenHere();
    } else if (e.width <= 0 && e.height <= 0) {
      _pictureActed = true;
      log('sound plays but no picture on mpv: trying the other player');
      _switchEngine();
    }
  }

  void _checkHealth() {
    if (!_accepting || _suspended || _dead) return;
    final now = DateTime.now();
    _watchPicture(now);
    if (!_ready) {
      final waited = now.difference(_openedAt);
      final errorAt = _errorAt;
      final refused = errorAt != null && now.difference(errorAt) > const Duration(milliseconds: 2500);
      // The engine stopped by itself (nothing loading, not paused by the user).
      final player = _engine;
      final idle = player != null &&
          waited > const Duration(seconds: 6) &&
          !player.playing &&
          !player.isBuffering;
      if (refused || idle || waited > const Duration(seconds: 25)) {
        log(refused ? 'open failed' : (idle ? 'open stopped' : 'open timed out'));
        if (!refused && !idle && _direct && _engineName == 'mpv') {
          // The direct picture mode hung on this device: go back to the standard one.
          log('direct mode did not start, back to standard mode');
          Store.setVideoMode('gpu');
        }
        _failed();
      }
      return;
    }
    if (_userPaused || _scrubbing) {
      _lastProgress = now;
      return;
    }
    // Sound but no picture: the standard picture mode could not start on this device.
    // Switch to the direct mode once (remembered for next time) and reopen.
    if (_pictureFailed &&
        _engineName == 'mpv' &&
        !_direct &&
        !kNoAutoDirect &&
        !_autoDirectTried &&
        now.difference(_openedAt) > const Duration(seconds: 3)) {
      _autoDirectTried = true;
      log('picture failed in standard mode, switching to direct mode');
      Store.setVideoMode('direct');
      _reopenHere();
      return;
    }
    final frozen = now.difference(_lastProgress);
    if (frozen > Duration(seconds: widget.live ? 14 : 40)) {
      log('stalled for ${frozen.inSeconds}s, reconnecting');
      _lastProgress = now;
      _failed();
    }
  }

  void _saveResume() {
    if (widget.live) return;
    final key = _entry.resumeKey;
    if (key == null || !_ready) return;
    final position = _lastPosition;
    if (_duration.inSeconds > 60 && position.inSeconds > _duration.inSeconds * 0.95) {
      Store.setResume(key, 0);
    } else if (position.inSeconds > 0) {
      Store.setResume(key, position.inSeconds);
    }
    // The home screen's Continue Watching follows along.
    try {
      ContinueWatching.note(_entry, position.inSeconds, _duration.inSeconds, next: _nextEntry);
    } catch (e) {
      log('continue watching note failed: ${e.runtimeType}');
    }
  }

  PlayEntry? get _nextEntry => _index + 1 < widget.entries.length ? widget.entries[_index + 1] : null;

  // ------------------------------------------------------- audio / subtitles

  void _readTracks(Tracks tracks) {
    bool real(String id) => id != 'auto' && id != 'no';
    final audio = tracks.audio.where((t) => real(t.id)).toList();
    final subtitle = tracks.subtitle.where((t) => real(t.id)).toList();
    _videoTracks = tracks.video.where((t) => real(t.id)).toList();
    if (audio.length == _audioTracks.length && subtitle.length == _subtitleTracks.length) return;
    _audioTracks = audio;
    _subtitleTracks = subtitle;
    log('tracks audio=${audio.length} subtitles=${subtitle.length}');
    if (_ready) _applyPreferredTracks();
    if (mounted && _panelOpen) setState(() {});
  }

  /// The language chosen last time is chosen again when the stream has it.
  void _applyPreferredTracks() {
    if (_tracksApplied) return;
    if (_audioTracks.isEmpty && _subtitleTracks.isEmpty) return;
    _tracksApplied = true;
    final wantAudio = Store.audioLanguage;
    if (_audioTracks.isNotEmpty) {
      _audioId = _audioTracks.first.id;
      if (wantAudio.isNotEmpty) {
        for (final t in _audioTracks) {
          if ((t.language ?? '') == wantAudio) {
            if (t.id != _audioId) _engine?.setAudioTrack(t);
            _audioId = t.id;
            break;
          }
        }
      }
    }
    final wantSubtitle = Store.subtitleLanguage;
    SubtitleTrack? chosen;
    if (wantSubtitle.isNotEmpty) {
      for (final t in _subtitleTracks) {
        if ((t.language ?? '') == wantSubtitle) {
          chosen = t;
          break;
        }
      }
    }
    _subtitleId = chosen?.id ?? 'no';
    _engine?.setSubtitleTrack(chosen ?? SubtitleTrack.no());
  }

  void _chooseAudio(AudioTrack track) {
    _audioId = track.id;
    _engine?.setAudioTrack(track);
    Store.setAudioLanguage(track.language ?? '');
    log('audio track=${track.language ?? track.id}');
  }

  void _chooseSubtitle(SubtitleTrack? track) {
    _subtitleId = track?.id ?? 'no';
    _engine?.setSubtitleTrack(track ?? SubtitleTrack.no());
    Store.setSubtitleLanguage(track?.language ?? '');
    log('subtitle track=${track == null ? 'off' : (track.language ?? track.id)}');
  }

  void _chooseSpeed(double speed) {
    _speed = speed;
    _engine?.setRate(speed);
    log('speed=$speed');
  }

  /// What the engine is doing right now, for the Quality panel (and for support).
  Future<List<String>> _streamFacts() async {
    final engine = _engine;
    if (engine == null) return const [];
    final facts = await engine.facts();
    log('facts ${facts.join(' | ')}');
    return facts;
  }

  String _variantLabel(VideoTrack track, int number) {
    final height = track.h ?? 0;
    final rate = track.bitrate ?? 0;
    final parts = <String>[
      if (height > 0) qualityOfHeight(height) else 'Version $number',
      if (rate > 0) '${(rate / 1000000).toStringAsFixed(1)} Mbit/s',
    ];
    return parts.join('  ·  ');
  }

  /// "Quality": the versions of this channel that the server lists, and the variants inside the
  /// stream when it has several. A stream that exists in one quality only is shown as such.
  Future<void> _openQuality() async {
    if (_panelOpen) return;
    _panelOpen = true;
    _hideTimer?.cancel();
    final names = [for (final e in widget.entries) e.title];
    final versions = widget.live ? otherVersions(names, _index) : const <int>[];
    final variants = _videoTracks.length > 1 ? _videoTracks : const <VideoTrack>[];
    log('panel=quality versions=${versions.length} variants=${variants.length}');
    final now = _videoHeight > 0 ? '${qualityOfHeight(_videoHeight)}  ($_videoSize)' : 'Unknown';
    final facts = await _streamFacts();
    if (!mounted) {
      _panelOpen = false;
      return;
    }
    final picked = await showDialog<int>(
      context: context,
      barrierColor: const Color(0x66000000),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => _SidePanel(
          alignment: Alignment.centerRight,
          title: 'Quality',
          children: [
            const _PanelHeading('Playing now'),
            _PanelNote(now),
            for (final fact in facts) _PanelNote(fact),
            if (variants.isNotEmpty) ...[
              const _PanelHeading('Quality of this stream'),
              _PanelRow(
                label: 'Automatic (best)',
                selected: _videoId == 'auto',
                autofocus: true,
                onTap: () {
                  _videoId = 'auto';
                  _engine?.setVideoTrack(VideoTrack.auto());
                  log('quality=auto');
                  refresh(() {});
                },
              ),
              for (var i = 0; i < variants.length; i++)
                _PanelRow(
                  label: _variantLabel(variants[i], i + 1),
                  selected: _videoId == variants[i].id,
                  onTap: () {
                    _videoId = variants[i].id;
                    _engine?.setVideoTrack(variants[i]);
                    log('quality=${variants[i].h ?? variants[i].id}');
                    refresh(() {});
                  },
                ),
            ],
            if (versions.isNotEmpty) ...[
              const _PanelHeading('Other versions of this channel'),
              for (var i = 0; i < versions.length; i++)
                _PanelRow(
                  label: '${qualityInName(names[versions[i]])}   ${names[versions[i]]}',
                  selected: false,
                  autofocus: variants.isEmpty && i == 0,
                  onTap: () => Navigator.of(ctx).pop(versions[i]),
                ),
            ],
            if (variants.isEmpty && versions.isEmpty)
              const _PanelNote('The server sends this in one quality only, so there is nothing to switch to. '
                  'A player cannot shrink a stream: the whole stream is downloaded either way.'),
            if (variants.isEmpty && versions.isEmpty)
              _PanelRow(label: 'OK', selected: false, autofocus: true, onTap: () => Navigator.of(ctx).pop()),
          ],
        ),
      ),
    );
    _panelOpen = false;
    if (!mounted) return;
    if (picked != null && picked != _index) {
      _tuneTo(picked);
    } else {
      _showOverlay();
    }
  }

  /// Picture Enhance never becomes a load: when pictures start being skipped (and it is not the
  /// network), the level steps down by itself and the device remembers its limit. The same for
  /// deinterlacing on Windows, once Enhance is off.
  Future<void> _watchEnhance() async {
    final e = _engine;
    final deinterlacing = e is MpvEngine && e.deinterlacing;
    if (e == null || !_ready || !_accepting || _suspended || _dead || (e.enhanceLevel <= 0 && !deinterlacing)) {
      _dropBase = -1;
      return;
    }
    final now = DateTime.now();
    // ExoPlayer: sound and time running but no picture made with the effects: go without.
    if (e is ExoEngine && !_sawFirstFrame && e.playing && now.difference(_readyAt) > const Duration(seconds: 8)) {
      log('picture enhance: no picture, turning it off on this device');
      Store.setEnhanceCap(0);
      _reopenHere();
      return;
    }
    if (_buffering || _userPaused || _scrubbing || now.difference(_readyAt) < const Duration(seconds: 6)) {
      _dropBase = -1; // a network pause or start-up hiccup is not the filter's fault
      return;
    }
    final dropped = await e.droppedFrames();
    if (!identical(e, _engine) || _buffering) return;
    if (_dropBase < 0 || dropped < _dropBase) {
      _dropBase = dropped;
      return;
    }
    final delta = dropped - _dropBase;
    _dropBase = dropped;
    var fps = await e.fps();
    if (fps <= 0) fps = 25;
    final perLook = fps * 3;
    if (delta > perLook * 0.08 && delta >= 6) {
      _heavyTicks++;
    } else {
      _heavyTicks = 0;
    }
    if (_heavyTicks < 2 && delta < perLook * 0.3) return;
    final level = e.enhanceLevel;
    if (level <= 0) {
      log('deinterlace: $delta pictures skipped in 3 s, off on this computer');
      Store.setWinDeint(false);
      _heavyTicks = 0;
      _dropBase = -1;
      if (e is MpvEngine) await e.stopDeinterlacing();
      return;
    }
    final lower = level - 1;
    log('picture enhance: $delta pictures skipped in 3 s, ${EnhanceLevel.label(level)} -> ${EnhanceLevel.label(lower)}');
    EnhanceLevel.tooHeavy(level);
    _heavyTicks = 0;
    _dropBase = -1;
    if (!await e.setEnhance(lower)) _reopenHere();
  }

  /// Opens the same stream again at the same place (after a picture-mode change).
  void _reopenHere() {
    _reuseNext = false;
    _saveResume();
    _fails = 0;
    _open(startAt: widget.live ? null : _position);
  }

  /// "Fix playback": no sound, wrong language or a picture that keeps stopping. One press does what
  /// support would do by hand: back to the first audio track, a bigger buffer for this server, the
  /// other player (ExoPlayer <-> MPV, remembered for this stream) and the same video opened again.
  void _fixPlayback() {
    final other = ExoEngine.available;
    final toMpv = _engineName == 'exo';
    log('fix playback: engine=$_engineName audio=${_audioTracks.length} size=$_videoSize '
        'buffer-score=${_streamKey.isEmpty ? 0 : Smooth.score(_streamKey)}');
    Store.setAudioLanguage('');            // the first audio track plays (a remembered language can be missing here)
    if (_streamKey.isNotEmpty) Smooth.stalled(_streamKey);   // one step bigger buffer
    if (other) {
      if (_streamKey.isNotEmpty) {
        if (toMpv) {
          Store.addExoNoSound(_streamKey);
        } else {
          Store.removeExoNoSound(_streamKey);
        }
      }
      _engineName = toMpv ? 'mpv' : 'exo';
      _engineSwitched = true;
    }
    _reuseNext = false;
    if (mounted) setState(() => _status = 'Fixing playback…');
    _saveResume();
    _fails = 0;
    _open(startAt: widget.live ? null : _position);
  }

  // Quality Guard: two stops within four minutes on a channel that has a lighter version.
  final List<DateTime> _guardStops = [];
  String _guardKey = '';
  bool _guardOffered = false;

  void _qualityGuard() {
    if (!Store.qualityGuard || !widget.live || !mounted || _panelOpen || _childOpen) return;
    if (_guardKey != _streamKey) {
      _guardKey = _streamKey;
      _guardStops.clear();
      _guardOffered = false;
    }
    if (_guardOffered) return;
    final now = DateTime.now();
    _guardStops
      ..add(now)
      ..removeWhere((t) => now.difference(t) > const Duration(minutes: 4));
    if (_guardStops.length < 2) return;
    final names = [for (final e in widget.entries) e.title];
    final here = qualityRank(qualityInName(names[_index]));
    int? target;
    for (final v in otherVersions(names, _index)) {   // best first: the nearest lighter one
      if (qualityRank(qualityInName(names[v])) > here) {
        target = v;
        break;
      }
    }
    if (target == null) return;
    _guardOffered = true;
    _offerLighter(target, names[target]);
  }

  Future<void> _offerLighter(int target, String name) async {
    _panelOpen = true;
    _hideTimer?.cancel();
    log('quality guard: offering ${qualityInName(name)}');
    final yes = await showDialog<bool>(
      context: context,
      barrierColor: const Color(0x66000000),
      builder: (ctx) => _SidePanel(
        alignment: Alignment.centerRight,
        title: 'Slow connection',
        children: [
          _PanelNote('This channel keeps stopping. ${qualityInName(name)} needs less internet and plays smoother.'),
          _PanelRow(
            label: 'Switch to ${qualityInName(name)}',
            selected: false,
            autofocus: true,
            onTap: () => Navigator.of(ctx).pop(true),
          ),
          _PanelRow(label: 'Keep this quality', selected: false, onTap: () => Navigator.of(ctx).pop(false)),
        ],
      ),
    );
    _panelOpen = false;
    if (!mounted) return;
    if (yes == true) {
      _tuneTo(target);
    } else {
      _showOverlay();
    }
  }

  void _chooseFit(int fit) {
    _fit = fit;
    log('fit=${_fitNames[fit]}');
  }

  Future<void> _openOptions() async {
    if (_panelOpen) return;
    _panelOpen = true;
    _hideTimer?.cancel();
    log('panel=options');
    var report = false;
    await showDialog<void>(
      context: context,
      barrierColor: const Color(0x66000000),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          void pick(VoidCallback action) {
            action();
            refresh(() {});
            if (mounted) setState(() {});
          }

          return _SidePanel(
            alignment: Alignment.centerRight,
            title: 'Audio and subtitles',
            children: [
              const _PanelHeading('Audio'),
              if (_audioTracks.isEmpty) const _PanelNote('This stream has one audio track.'),
              _PanelRow(
                label: t('Fix playback'),
                selected: false,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _fixPlayback();
                },
              ),
              const _PanelNote('Press it when there is no sound, the language is wrong or the picture keeps stopping.'),
              _PanelRow(
                label: t('Why is it buffering?'),
                selected: false,
                onTap: () {
                  Navigator.of(ctx).pop();
                  showBufferCheck(context, _entry.urls.isEmpty ? '' : _entry.urls[_urlIndex % _entry.urls.length]);
                },
              ),
              for (var i = 0; i < _audioTracks.length; i++)
                _PanelRow(
                  label: trackLabel(_audioTracks[i].language, _audioTracks[i].title, i + 1),
                  selected: _audioTracks[i].id == _audioId,
                  autofocus: _audioTracks[i].id == _audioId,
                  onTap: () => pick(() => _chooseAudio(_audioTracks[i])),
                ),
              const _PanelHeading('Subtitles'),
              _PanelRow(
                label: 'Off',
                selected: _subtitleId == 'no',
                autofocus: _audioTracks.isEmpty,
                onTap: () => pick(() => _chooseSubtitle(null)),
              ),
              if (_subtitleTracks.isEmpty)
                const _PanelNote('This stream has no subtitles. They come with the film or channel itself: most films and series have them, many live channels do not. Try another version of the title, or another channel.'),
              for (var i = 0; i < _subtitleTracks.length; i++)
                _PanelRow(
                  label: trackLabel(_subtitleTracks[i].language, _subtitleTracks[i].title, i + 1),
                  selected: _subtitleTracks[i].id == _subtitleId,
                  onTap: () => pick(() => _chooseSubtitle(_subtitleTracks[i])),
                ),
              if (_subtitleTracks.isNotEmpty) ...[
                const _PanelHeading('Subtitle size'),
                _PanelChips(
                  labels: const ['Small', 'Medium', 'Large', 'XL'],
                  selected: Store.subSize,
                  onTap: (i) => pick(() {
                    Store.setSubSize(i);
                    SubtitleLook.changed();
                  }),
                ),
              ],
              if (!widget.live) ...[
                const _PanelHeading('Speed'),
                _PanelChips(
                  labels: [for (final s in _speeds) '${s}x'],
                  selected: _speeds.indexOf(_speed),
                  onTap: (i) => pick(() => _chooseSpeed(_speeds[i])),
                ),
              ],
              const _PanelHeading('Picture'),
              _PanelChips(
                labels: _fitNames,
                selected: _fit,
                onTap: (i) => pick(() => _chooseFit(i)),
              ),
              const _PanelHeading('Sleep timer'),
              _PanelChips(
                labels: SleepTimer.labels,
                selected: SleepTimer.chosenIndex,
                onTap: (i) => pick(() => SleepTimer.set(SleepTimer.choices[i])),
              ),
              _PanelNote(SleepTimer.ends.value == null
                  ? 'The video stops by itself after the time you pick.'
                  : '${SleepTimer.endsText}. A minute before, you can keep watching.'),
              _PanelHeading(t('Help')),
              _PanelRow(
                label: t('Report a problem'),
                selected: false,
                onTap: () {
                  report = true;
                  Navigator.of(ctx).pop();
                },
              ),
            ],
          );
        },
      ),
    );
    _panelOpen = false;
    if (report && mounted) {
      // The video goes on playing behind; the report says what it is playing.
      _panelOpen = true;
      await showReportDialog(context);
      _panelOpen = false;
    }
    if (mounted) _showOverlay();
  }

  /// The full TV Guide. Picking a channel tunes to it; picking a past programme with a
  /// recording plays it (catch-up) and comes back to live TV afterwards.
  Future<void> _openGuide() async {
    if (_panelOpen || !widget.live) return;
    _panelOpen = true;
    _hideTimer?.cancel();
    log('panel=guide');
    final picked = await Navigator.of(context).push<GuideResult>(MaterialPageRoute(
      builder: (_) => GuideScreen(api: widget.api, entries: widget.entries, index: _zapTarget ?? _index),
    ));
    _panelOpen = false;
    if (!mounted) return;
    final channel = picked?.channel;
    final archive = picked?.archive;
    if (channel != null && channel != _index) {
      _tuneTo(channel);
    } else if (archive != null) {
      await _playArchive(archive);
    } else {
      _showOverlay();
    }
  }

  /// Plays a recording on its own screen. The live stream is closed first (most accounts
  /// allow one connection) and opened again when the customer comes back.
  Future<void> _playArchive(PlayEntry entry) async {
    _suspended = true;
    _accepting = false;
    _generation++;
    _retryTimer?.cancel();
    await _closePlayer();
    if (!mounted) return;
    log('guide catch-up');
    _childOpen = true;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PlayerScreen(api: widget.api, entries: [entry], index: 0, live: false),
    ));
    _childOpen = false;
    if (!mounted) return;
    if (_pipOk) Pip.arm(Store.autoPip);
    _keepScreenOn(true);
    _suspended = false;
    _fails = 0;
    _open();
  }

  Future<void> _openChannels() async {
    if (_panelOpen || !widget.live || widget.entries.length < 2) return;
    _panelOpen = true;
    _hideTimer?.cancel();
    log('panel=channels');
    const rowHeight = 42.0;
    final scroll = ScrollController(initialScrollOffset: (_index < 4 ? 0 : _index - 4) * rowHeight);
    final picked = await showDialog<int>(
      context: context,
      barrierColor: const Color(0x66000000),
      builder: (ctx) => _SidePanel(
        alignment: Alignment.centerLeft,
        title: 'Channels',
        list: ListView.builder(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
          itemExtent: rowHeight,
          itemCount: widget.entries.length,
          itemBuilder: (context, i) => _PanelRow(
            label: '${i + 1}   ${widget.entries[i].title}',
            selected: i == _index,
            autofocus: i == _index,
            onTap: () => Navigator.of(ctx).pop(i),
          ),
        ),
      ),
    );
    scroll.dispose();
    _panelOpen = false;
    if (!mounted) return;
    if (picked != null && picked != _index) {
      _tuneTo(picked);
    } else {
      _showOverlay();
    }
  }

  // ---------------------------------------------------------------- controls

  /// True while the remote is on one of the buttons of the control bar.
  bool get _onControls => _overlay && _focus.hasFocus && !_focus.hasPrimaryFocus;

  /// Shows the control bar. With [focus] the remote lands on its main button.
  void _showOverlay({bool focus = false}) {
    _hideTimer?.cancel();
    if (!_overlay && mounted) setState(() => _overlay = true);
    if (focus && !_dead) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _overlay && !_panelOpen && _focus.hasPrimaryFocus) _mainButton.requestFocus();
      });
      // The bar may already be on screen (nothing to redraw): ask for a frame, so the remote
      // lands on the button at once and not with the next picture update.
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    _hideTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted || _dead || _userPaused || _scrubbing || _panelOpen || _zapTarget != null || _seekTarget != null) {
        return;
      }
      _hideOverlay();
    });
  }

  void _hideOverlay() {
    _hideTimer?.cancel();
    if (!_focus.hasPrimaryFocus) _focus.requestFocus();
    if (_overlay && mounted) setState(() => _overlay = false);
  }

  void _toggleOverlay() {
    if (_overlay && !_dead && !_userPaused) {
      _hideOverlay();
    } else {
      _showOverlay();
    }
  }

  void _tuneTo(int index) {
    _zapTimer?.cancel();
    _saveResume();
    _resetEngine();
    _reuseNext = true;
    _holdPicture = false;
    _heldPicture = null;
    if (widget.live && index != _index) _prevIndex = _index;
    setState(() {
      _index = index;
      _zapTarget = null;
      _urlIndex = 0;
      _fails = 0;
      _playedThisUrl = false;
      _epg = const [];
      _lastPosition = Duration.zero;
    });
    _noteLastChannel();
    _open();
    _scheduleEpg();
    _showOverlay();
    _voiceState();
  }

  /// Live: this channel is the one the app may start with next time (Settings › Live Player).
  void _noteLastChannel() {
    if (!widget.live || widget.entries.isEmpty) return;
    final item = _entry.item;
    if (item != null) Store.setLastLive(item);
  }

  /// "Last channel": back to the channel watched before this one (again = back and forth).
  void _lastChannel() {
    final prev = _prevIndex;
    if (!widget.live || prev == null || prev < 0 || prev >= widget.entries.length || prev == _index) {
      _toast(t('No previous channel yet.'));
      _showOverlay();
      return;
    }
    log('last channel');
    _tuneTo(prev);
  }

  /// Start Over is possible here: an Xtream channel whose server keeps recordings (catch-up).
  bool get _canStartOver => widget.live && widget.api is XtreamApi && (_entry.item?.archive ?? false);

  /// The programme on now, from the guide of this channel (null when the guide has none).
  XEpg? _programmeNow() {
    final now = DateTime.now();
    for (final e in _epg) {
      if (!e.start.isAfter(now) && e.end.isAfter(now)) return e;
    }
    return null;
  }

  /// Start Over: the programme on now plays from its beginning (the server's recording); when
  /// it is over or the customer goes back, live TV carries on.
  Future<void> _startOver() async {
    if (!widget.live || _panelOpen || _childOpen) return;
    final api = widget.api;
    final item = _entry.item;
    if (api is! XtreamApi || item == null || !item.archive) {
      _toast(t('Start Over works on channels with catch-up (recordings on the server).'));
      return;
    }
    final current = _programmeNow();
    if (current == null) {
      _toast(_epg.isEmpty ? t('The TV guide of this channel is not loaded yet.') : t('The TV guide shows no programme on now.'));
      return;
    }
    log('start over');
    _hideTimer?.cancel();
    await _playArchive(PlayEntry(
      title: current.title.isEmpty ? _entry.title : current.title,
      subtitle: '${_entry.title}  ·  ${t('Start Over')}  ·  ${formatClock(current.start)} – ${formatClock(current.end)}',
      urls: api.timeshiftUrls(item.id, current.start, current.end),
      logo: _entry.logo,
    ));
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        duration: const Duration(milliseconds: 2600),
        behavior: SnackBarBehavior.floating,
        width: 460,
        content: Text(text, textAlign: TextAlign.center),
      ));
  }

  // ------------------------------------------------------------------- voice

  /// Tells Alexa / the Google Assistant what plays here, so they know what "pause", "next" or
  /// "rewind" can do (a live channel has no pause; "rewind" / "restart" there is Start Over).
  void _voiceState() {
    if (!mounted || _childOpen || _suspended || widget.entries.isEmpty) return;
    final many = widget.entries.length > 1;
    if (widget.live) {
      Voice.state(
        title: _entry.title,
        playing: !_dead && (_ready || _adopting),
        buffering: !_dead && (_buffering || (!_ready && !_adopting)),
        canSeek: _canStartOver,
        canNext: many,
        canPrevious: many,
      );
    } else {
      Voice.state(
        title: _entry.title,
        playing: _ready && !_userPaused && !_dead,
        buffering: _buffering && !_userPaused && !_dead,
        positionMs: _position.inMilliseconds,
        durationMs: _duration.inMilliseconds,
        speed: _speed,
        canPause: true,
        canSeek: _duration > Duration.zero,
        canNext: _index + 1 < widget.entries.length,
        canPrevious: true,
      );
    }
  }

  /// A command from Alexa / the Google Assistant (through Android's media session).
  @override
  void onVoiceCommand(String command, int positionMs) {
    if (!mounted || _childOpen) return;
    switch (command) {
      case 'play':
        _voiceDo(const VoiceCommand('play'));
      case 'pause':
      case 'stop':
        _voiceDo(const VoiceCommand('pause'));
      case 'next':
        _voiceDo(const VoiceCommand('next'));
      case 'previous':
        _voiceDo(const VoiceCommand('previous'));
      case 'forward':
        _voiceDo(const VoiceCommand('forward', seconds: 10));
      case 'rewind':
        _voiceDo(const VoiceCommand('back', seconds: 10));
      case 'seek':
        if (widget.live) {
          // "Alexa, rewind" / "restart" on a live channel: Start Over. Forward is not possible.
          if (positionMs <= 1000) {
            _startOver();
          } else {
            _toast(t('Live TV cannot go forward.'));
          }
        } else if (positionMs >= 0) {
          _seekTo(Duration(milliseconds: positionMs));
        }
    }
  }

  /// Seeks a film / episode to [to] (kept inside the video).
  void _seekTo(Duration to) {
    if (widget.live || !_ready || _duration <= Duration.zero) return;
    _seekTimer?.cancel();
    _seekPresses = 0;
    _previewSeek(to);
    final target = _seekTarget;
    if (target != null) _commitSeek(target);
  }

  /// Carries out what was said (to the app's microphone or to an assistant).
  void _voiceDo(VoiceCommand c) {
    log('voice do ${c.action}');
    switch (c.action) {
      case 'play':
        if (_dead) {
          _retryNow();
        } else if (!widget.live && _userPaused) {
          _togglePause();
        } else {
          _showOverlay();
        }
      case 'pause':
        if (widget.live) {
          _toast(t('A live channel cannot pause.'));
        } else if (_ready && !_userPaused) {
          _togglePause();
        }
      case 'next':
        if (widget.live) {
          _zap(1);
        } else if (_index + 1 < widget.entries.length) {
          _step(1);
        } else {
          _toast(t('There is no next episode.'));
        }
      case 'previous':
        if (widget.live) {
          _zap(-1);
        } else if (_index == 0 || _position > const Duration(seconds: 15)) {
          _seekTo(Duration.zero);
        } else {
          _step(-1);
        }
      case 'last':
        if (widget.live) _lastChannel();
      case 'startover':
        if (widget.live) {
          _startOver();
        } else {
          _seekTo(Duration.zero);
        }
      case 'forward':
      case 'back':
        final back = c.action == 'back';
        if (widget.live) {
          if (back) {
            _startOver();
          } else {
            _toast(t('Live TV cannot go forward.'));
          }
        } else {
          _seekTo(_position + Duration(seconds: back ? -c.seconds : c.seconds));
        }
      case 'channel':
        if (widget.live && c.index >= 0 && c.index < widget.entries.length) {
          if (c.index != _index) {
            _tuneTo(c.index);
          } else {
            _showOverlay();
          }
        }
      default:
        _toast(c.heard.isEmpty ? t('Nothing was heard. Try again.') : '${t('Not understood:')} "${c.heard}"');
    }
  }

  /// The app's own microphone (phones, Android / Google TV boxes): say a channel, "next",
  /// "pause", "back 30 seconds", "start over"...
  Future<void> _voiceListen() async {
    if (!Voice.canListen || _panelOpen || _childOpen) return;
    _hideTimer?.cancel();
    _panelOpen = true;
    final heard = await Voice.listen(
        prompt: widget.live ? t('Say a channel name, "next" or "start over"') : t('Say "pause", "next" or "back 30 seconds"'));
    _panelOpen = false;
    if (!mounted) return;
    if (heard.isEmpty) {
      _showOverlay();
      return;
    }
    _voiceDo(parseVoice(heard,
        live: widget.live, channels: widget.live ? [for (final e in widget.entries) e.title] : const <String>[]));
    _showOverlay();
  }

  void _zap(int step) {
    final count = widget.entries.length;
    if (count < 2) {
      _showOverlay();
      return;
    }
    final target = ((_zapTarget ?? _index) + step) % count;
    setState(() => _zapTarget = target < 0 ? target + count : target);
    _showOverlay();
    // Open only after the remote has been still for a moment, so skimming
    // through channels does not start a stream for every key press.
    _zapTimer?.cancel();
    _zapTimer = Timer(const Duration(milliseconds: 280), () {
      final next = _zapTarget;
      if (mounted && next != null) _tuneTo(next);
    });
  }

  void _togglePause() {
    if (!_ready || widget.live) {
      _showOverlay();
      return;
    }
    if (_userPaused) {
      _userPaused = false;
      _lastProgress = DateTime.now();
      _engine?.play();
    } else {
      _userPaused = true;
      _engine?.pause();
    }
    log(_userPaused ? 'paused' : 'resumed');
    setState(() {});
    _showOverlay();
    _voiceState();
  }

  void _seek(int direction) {
    if (!_ready || widget.live || _duration <= Duration.zero) return;
    _seekPresses++;
    final step = _seekPresses > 16 ? 60 : (_seekPresses > 6 ? 30 : 10);
    _previewSeek((_seekTarget ?? _position) + Duration(seconds: step * direction));
    _seekTimer?.cancel();
    _seekTimer = Timer(const Duration(milliseconds: 400), () {
      _seekPresses = 0;
      final to = _seekTarget;
      if (to != null) _commitSeek(to);
    });
  }

  void _previewSeek(Duration target) {
    var to = target;
    if (to < Duration.zero) to = Duration.zero;
    final end = _duration - const Duration(seconds: 3);
    if (end > Duration.zero && to > end) to = end;
    setState(() => _seekTarget = to);
    _showOverlay();
  }

  Future<void> _commitSeek(Duration to) async {
    if (!mounted || !_ready) return;
    _lastProgress = DateTime.now();
    try {
      await _engine?.seek(to);
    } catch (_) {}
    if (!mounted) return;
    _position = to;
    _lastPosition = to;
    setState(() => _seekTarget = null);
    _showOverlay();
    _voiceState();
  }

  void _toggleFavourite() {
    final item = _entry.item;
    if (item == null) return;
    final added = Store.toggleFavourite(item);
    log('favourite ${added ? 'added' : 'removed'}');
    setState(() => _buttonLabel = added ? 'Added to Favourites' : 'Removed from Favourites');
    _showOverlay();
  }

  void _step(int direction) {
    final next = _index + direction;
    if (next >= 0 && next < widget.entries.length) _tuneTo(next);
  }

  void _cycleFit() {
    _fit = (_fit + 1) % _fits.length;
    log('fit=${_fitNames[_fit]}');
    setState(() => _buttonLabel = 'Picture: ${_fitNames[_fit]}');
    _showOverlay();
  }

  void _retryNow() {
    _fails = 0;
    _urlIndex = 0;
    _playedThisUrl = false;
    _open(startAt: widget.live ? null : _lastPosition);
  }

  void _tap() {
    if (_hints) {
      _dismissHints();
      return;
    }
    if (_dead) {
      _retryNow();
    } else {
      _toggleOverlay();
    }
    if (mounted) setState(() {});
  }

  void _close() {
    if (mounted) Navigator.of(context).pop();
  }


  bool _isOk(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.select ||
      k == LogicalKeyboardKey.enter ||
      k == LogicalKeyboardKey.numpadEnter ||
      k == LogicalKeyboardKey.gameButtonA;

  /// Remote keys.
  ///
  /// Bar hidden:  OK shows the buttons. Movies: Left / Right jump. Live: Up / Down change
  ///              channel, Left = channel list, Right = audio and subtitles, hold OK = favourite.
  /// On the bar:  Left / Right move between the buttons, OK presses one (hold OK on the jump
  ///              buttons to keep jumping), Back hides the bar.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final k = event.logicalKey;
    final down = event is KeyDownEvent;
    final up = event is KeyUpEvent;

    // The first-time tips: any key puts them away.
    if (_hints) {
      if (down) _dismissHints();
      return KeyEventResult.handled;
    }

    // Keys that mean the same wherever the focus is.
    if (!up) {
      if (k == LogicalKeyboardKey.contextMenu) {
        if (down) _openOptions();
        return KeyEventResult.handled;
      }
      // The remote's Guide / EPG key.
      if (widget.live && (k == LogicalKeyboardKey.guide || k == LogicalKeyboardKey.info)) {
        if (down) _openGuide();
        return KeyEventResult.handled;
      }
      // The remote's search / microphone key (when Android gives it to the app): voice command.
      if (k == LogicalKeyboardKey.browserSearch && Voice.canListen) {
        if (down) _voiceListen();
        return KeyEventResult.handled;
      }
      if (widget.live) {
        if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.channelUp) {
          _zap(1);
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.channelDown) {
          _zap(-1);
          return KeyEventResult.handled;
        }
        // The remote's Last / Recall key, or Fast-forward: back to the channel watched before.
        if (k == LogicalKeyboardKey.mediaLast || k == LogicalKeyboardKey.mediaFastForward) {
          if (down) _lastChannel();
          return KeyEventResult.handled;
        }
        // Rewind: Start Over (the programme on now from its beginning, on catch-up channels).
        if (k == LogicalKeyboardKey.mediaRewind) {
          if (down) _startOver();
          return KeyEventResult.handled;
        }
      } else {
        if (k == LogicalKeyboardKey.mediaRewind) {
          _seek(-1);
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.mediaFastForward) {
          _seek(1);
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.mediaPlayPause || k == LogicalKeyboardKey.space) {
          if (down) _togglePause();
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.mediaPlay) {
          if (down && _userPaused) _togglePause();
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.mediaPause) {
          if (down && !_userPaused) _togglePause();
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.mediaTrackNext) {
          if (down) _step(1);
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.mediaTrackPrevious) {
          if (down) _step(-1);
          return KeyEventResult.handled;
        }
      }
    }

    if (_onControls) {
      // The focused button gets OK. Any key keeps the bar on screen.
      if (down) _showOverlay();
      final left = k == LogicalKeyboardKey.arrowLeft;
      final right = k == LogicalKeyboardKey.arrowRight;
      // On the time bar: Left / Right jump back / forward, OK pauses, Down goes back to the buttons.
      if (_timelineNode.hasPrimaryFocus) {
        if (up) return KeyEventResult.handled;
        if (left || right) {
          _seek(right ? 1 : -1);
        } else if (k == LogicalKeyboardKey.arrowDown) {
          if (down) _mainButton.requestFocus();
        } else if (_isOk(k)) {
          if (down) _togglePause();
        } else {
          return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      }
      // Movies: Up from the buttons goes to the time bar.
      if (!up && k == LogicalKeyboardKey.arrowUp && !widget.live && _duration > Duration.zero) {
        if (down) _timelineNode.requestFocus();
        return KeyEventResult.handled;
      }
      // Left / Right step along the bar here, button by button. Leaving it to Flutter's
      // "nearest thing in that direction" search could get stuck on the big Pause button.
      if (!up && (left || right)) {
        final current = FocusManager.instance.primaryFocus;
        if (current != null) {
          final moved = right ? current.nextFocus() : current.previousFocus();
          if (!moved) current.focusInDirection(right ? TraversalDirection.right : TraversalDirection.left);
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (_isOk(k)) {
      if (down) {
        _okDown = true;
        _okLong = false;
      } else if (event is KeyRepeatEvent) {
        if (_okDown && !_okLong && widget.live && !_dead) {
          _okLong = true;
          _toggleFavourite();
        }
      } else if (up) {
        final tap = _okDown && !_okLong;
        _okDown = false;
        _okLong = false;
        if (tap) {
          if (_dead) {
            _retryNow();
          } else {
            _showOverlay(focus: true);
          }
        }
      }
      return KeyEventResult.handled;
    }
    if (up) return KeyEventResult.ignored;

    if (widget.live) {
      // The bar is on screen but the remote is not on it yet (it appeared by itself after a
      // channel change): Left / Right go onto its buttons instead of opening a side panel.
      if (_overlay && !_dead && (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight)) {
        if (down) {
          _mainButton.requestFocus();
          _showOverlay();
        }
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowLeft) {
        if (down) _openChannels();
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowRight) {
        if (down) _openOptions();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (k == LogicalKeyboardKey.arrowLeft) {
      _seek(-1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowRight) {
      _seek(1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      if (down) _showOverlay(focus: true);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // --------------------------------------------------------------------- EPG

  void _scheduleEpg() {
    _epgTimer?.cancel();
    final id = _entry.epgId;
    if (!widget.live || id == null) return;
    final index = _index;
    _epgTimer = Timer(const Duration(milliseconds: 1500), () async {
      try {
        final list = await widget.api.shortEpg(id);
        if (!mounted || index != _index) return;
        setState(() => _epg = list);
      } catch (_) {}
    });
  }

  // ---------------------------------------------------------------------- UI

  /// The start poster is up: nothing playing yet and no kept picture to show instead.
  bool get _posterUp => !_ready && !_adopting && !_dead && !_holdPicture;

  @override
  Widget build(BuildContext context) {
    final busy = _status != null || (_buffering && !_userPaused);
    Playback.report(busy && !_dead);
    final shown = widget.entries[_zapTarget ?? _index];
    final engine = _engine;
    return PopScope(
      // Back first puts the control bar away, the next Back leaves the player.
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_hints) {
          _dismissHints();
          return;
        }
        if (_onControls) {
          _hideOverlay();
        } else {
          _close();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _tap,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // The picture is hidden until it really plays, so the last frame of the previous
                // channel never shows under the new channel's name.
                // Reconnecting the same channel: the last picture (MPV's still) stays behind.
                if (_holdPicture && !_ready && _heldPicture != null)
                  Image.memory(_heldPicture!, fit: _fits[_fit], gaplessPlayback: true, cacheWidth: 1280),
                if (engine != null)
                  Opacity(
                    opacity: (_ready || _adopting || (_holdPicture && engine.reusable)) ? 1 : 0,
                    child: IgnorePointer(
                      child: ExcludeFocus(
                        // Subtitles sit above the controls while those are on screen.
                        child: engine.view(fit: _fits[_fit], subtitlePad: _overlay ? 150 : 26),
                      ),
                    ),
                  )
                else
                  const SizedBox.expand(),
                // Instant start: the logo / poster is there at once (never a black screen) and
                // fades into the video when its first picture is ready. Not over a stream the
                // preview handed over, nor over the last picture kept during a reconnect.
                StartPoster(
                  key: ValueKey('poster-${_zapTarget ?? _index}'),
                  visible: _posterUp,
                  url: shown.logo,
                  title: shown.title,
                  subtitle: shown.subtitle,
                  live: widget.live,
                ),
                if (busy && !_dead)
                  SoftPulse(
                    // One per stream: it starts again for the next channel or a pause to buffer,
                    // and shows only when that takes longer than half a second.
                    key: ValueKey('loading-$_index-$_ready'),
                    label: _status == 'Loading…' ? null : _status,
                  ),
                if (_dead) Center(child: _DeadMessage(text: _status ?? '', detail: _lastError)),
                IgnorePointer(
                  ignoring: !_overlay || _pip,
                  child: AnimatedOpacity(
                    opacity: _overlay && !_pip ? 1 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: ExcludeFocus(excluding: !_overlay || _dead, child: _overlayLayer(shown)),
                  ),
                ),
                if (_hints) _HintsCard(live: widget.live, onClose: _dismissHints),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _button(IconData icon, String label, VoidCallback onTap, {double size = 44, FocusNode? node, bool active = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: TvFocus(
        focusNode: node,
        radius: size / 2,
        color: const Color(0x8C10131A),
        onTap: onTap,
        onFocus: () {
          if (_buttonLabel != label) setState(() => _buttonLabel = label);
        },
        child: SizedBox(
          width: size - 5,
          height: size - 5,
          child: Icon(icon, size: size * 0.5, color: active ? C.accent : Colors.white),
        ),
      ),
    );
  }

  Widget _overlayLayer(PlayEntry shown) {
    final item = shown.item;
    final favourite = item != null && Store.isFavourite(item);
    final many = widget.entries.length > 1;
    final number = (_zapTarget ?? _index) + 1;

    final List<Widget> centre = widget.live
        ? [
            if (many) _button(Icons.list_rounded, t('Channel list'), _openChannels, node: _mainButton, size: 52),
            if (many) _button(Icons.skip_previous_rounded, 'Previous channel', () => _zap(-1)),
            if (many) _button(Icons.skip_next_rounded, 'Next channel', () => _zap(1)),
            if (many && _prevIndex != null)
              _button(Icons.history_rounded, '${t('Last channel')} (${widget.entries[_prevIndex!.clamp(0, widget.entries.length - 1)].title})', _lastChannel),
            _button(Icons.calendar_view_day_rounded, t('TV Guide'), _openGuide),
            if (_canStartOver) _button(Icons.replay_rounded, t('Start Over'), _startOver),
          ]
        : [
            if (many) _button(Icons.skip_previous_rounded, 'Previous episode', () => _step(-1)),
            _button(Icons.fast_rewind_rounded, 'Back 10 seconds (hold for more)', () => _seek(-1)),
            _button(
              _userPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
              _userPaused ? t('Play') : t('Pause'),
              _togglePause,
              node: _mainButton,
              size: 60,
            ),
            _button(Icons.fast_forward_rounded, 'Forward 10 seconds (hold for more)', () => _seek(1)),
            if (many) _button(Icons.skip_next_rounded, 'Next episode', () => _step(1)),
          ];
    final List<Widget> side = [
      if (Voice.canListen) _button(Icons.mic_rounded, t('Voice'), _voiceListen),
      _button(Icons.audiotrack_rounded, t('Audio language'), _openOptions, node: widget.live && !many ? _mainButton : null),
      _button(Icons.closed_caption_rounded, t('Subtitles'), _openOptions),
      _button(Icons.aspect_ratio_rounded, 'Picture: ${_fitNames[_fit]}', _cycleFit),
      _button(Icons.high_quality_rounded, t('Quality'), _openQuality),
      if (_pipOk) _button(Icons.picture_in_picture_alt_rounded, t('Picture in Picture'), _enterPip),
      if (Cast.available && _entry.urls.isNotEmpty) _button(Icons.cast_rounded, t('Cast to TV'), _cast),
      if (!widget.live) _button(Icons.speed_rounded, 'Speed ${_speed}x', _openOptions),
      if (widget.live && item != null)
        _button(favourite ? Icons.star_rounded : Icons.star_border_rounded,
            favourite ? 'Remove from Favourites' : 'Add to Favourites', _toggleFavourite,
            active: favourite),
      _button(Icons.undo_rounded, t('Back'), _close),
    ];

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(26, 18, 34, 46),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xD9000000), Colors.transparent],
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // For touch screens; the remote uses the Back key or the Back button of the bar.
              ExcludeFocus(child: _RoundButton(icon: Icons.arrow_back_rounded, size: 44, onTap: _close)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            widget.live ? '$number.  ${shown.title}' : shown.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                          ),
                        ),
                        if (favourite) ...[
                          const SizedBox(width: 10),
                          const Icon(Icons.star_rounded, color: C.accent, size: 20),
                        ],
                      ],
                    ),
                    if (shown.subtitle.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(shown.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14.5, color: Color(0xFFD5DAE3))),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              // Which playlist this comes from (its name on the website).
              Container(
                constraints: const BoxConstraints(maxWidth: 240),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: [C.accent.withValues(alpha: 0.85), const Color(0xCC7A0F16)]),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.playlist_play_rounded, size: 18, color: Colors.white),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        Store.playlistName.isNotEmpty ? Store.playlistName : widget.api.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Colors.white),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Text(formatClock(DateTime.now()), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
        const Spacer(),
        Container(
          padding: const EdgeInsets.fromLTRB(28, 44, 28, 16),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, Color(0xF0000000)],
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              // Logo / poster with the picture size under it.
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      width: widget.live ? 76 : 70,
                      height: widget.live ? 76 : 100,
                      color: const Color(0x8C10131A),
                      padding: EdgeInsets.all(widget.live ? 6 : 0),
                      child: NetImage(
                        shown.logo,
                        fit: widget.live ? BoxFit.contain : BoxFit.cover,
                        cacheWidth: 200,
                        fallback: widget.live ? Icons.tv : Icons.movie_rounded,
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(_zapTarget == null ? _videoSize : '',
                      style: const TextStyle(fontSize: 11.5, color: Color(0xFFD5DAE3), fontWeight: FontWeight.w600)),
                ],
              ),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.live) _guide() else _timeline(),
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 66,
                      // On a small screen (a phone) the buttons get smaller instead of running off the edge.
                      child: LayoutBuilder(
                        builder: (context, box) => Row(
                          children: [
                            // Name of the button the remote is on.
                            Expanded(
                              child: Text(_buttonLabel,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13, height: 1.2, color: C.dim)),
                            ),
                            ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: box.maxWidth > 120 ? box.maxWidth - 120 : 0.0),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [...centre, const SizedBox(width: 22), ...side],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Live TV: what is on now and next.
  Widget _guide() {
    final now = DateTime.now();
    XEpg? current;
    XEpg? next;
    if (_zapTarget == null) {
      for (final e in _epg) {
        if (!e.start.isAfter(now) && e.end.isAfter(now)) {
          current = e;
        } else if (e.start.isAfter(now) && next == null) {
          next = e;
        }
      }
    }
    final double progress = current == null
        ? 0.0
        : (now.difference(current.start).inSeconds / (current.end.difference(current.start).inSeconds.clamp(1, 1 << 30)))
            .clamp(0.0, 1.0)
            .toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                current == null
                    ? 'No TV guide for this channel'
                    : '${formatClock(current.start)} – ${formatClock(current.end)}   ${current.title}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: current == null ? 13.5 : 17,
                  fontWeight: current == null ? FontWeight.w500 : FontWeight.w700,
                  color: current == null ? C.dim : C.text,
                ),
              ),
            ),
            // Catch-up channel: the programme can start over (Rewind key or the button).
            if (current != null && _canStartOver) ...[
              const SizedBox(width: 12),
              const Icon(Icons.fast_rewind_rounded, size: 16, color: C.accent),
              const SizedBox(width: 4),
              Text(t('Start Over'),
                  style: const TextStyle(fontSize: 12.5, color: C.accent, fontWeight: FontWeight.w800)),
            ],
          ],
        ),
        const SizedBox(height: 7),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            minHeight: 4,
            value: progress,
            color: C.accent,
            backgroundColor: const Color(0x44FFFFFF),
          ),
        ),
        if (next != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('Next  ${formatClock(next.start)}   ${next.title}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14, color: Color(0xFFD5DAE3))),
          ),
      ],
    );
  }

  /// Movies and episodes: time, bar that can be dragged by touch, total length.
  Widget _timeline() {
    final duration = _duration;
    final position = _seekTarget ?? _position;
    final known = duration > Duration.zero;
    final double value = known ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0).toDouble() : 0.0;
    return Row(
      children: [
        Text(formatTime(position), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        Expanded(
          child: Focus(
            focusNode: _timelineNode,
            onFocusChange: (has) {
              if (has) _buttonLabel = 'Left / Right to jump back or forward, Down for the buttons';
              if (mounted) setState(() {});
            },
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: C.accent,
                inactiveTrackColor: const Color(0x44FFFFFF),
                thumbColor: C.accent,
                trackHeight: _timelineNode.hasPrimaryFocus ? 8 : 5,
                thumbShape: RoundSliderThumbShape(enabledThumbRadius: _timelineNode.hasPrimaryFocus ? 12 : 7),
                overlayShape: RoundSliderOverlayShape(overlayRadius: _timelineNode.hasPrimaryFocus ? 22 : 18),
                overlayColor: _timelineNode.hasPrimaryFocus ? const Color(0x66FFC400) : const Color(0x33FFC400),
              ),
              // The slider itself never takes the remote: the time bar's own focus does.
              child: ExcludeFocus(
                child: Slider(
                value: value,
                onChangeStart: known
                    ? (_) {
                        _scrubbing = true;
                        _hideTimer?.cancel();
                      }
                    : null,
                onChanged: known ? (v) => _previewSeek(duration * v) : null,
                onChangeEnd: known
                    ? (v) {
                        _scrubbing = false;
                        _commitSeek(duration * v);
                      }
                    : null,
              ),
              ),
            ),
          ),
        ),
        Text(formatTime(duration), style: const TextStyle(fontSize: 15, color: Color(0xFFD5DAE3))),
      ],
    );
  }
}

/// Round, tappable control drawn over the picture (touch only).
class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.onTap, this.size = 48});
  final IconData icon;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0x73000000),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        canRequestFocus: false,
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(icon, size: size * 0.58, color: Colors.white),
        ),
      ),
    );
  }
}

/// Panel over one side of the picture (channel list, audio and subtitles).
class _SidePanel extends StatelessWidget {
  const _SidePanel({required this.alignment, required this.title, this.children, this.list});
  final Alignment alignment;
  final String title;
  final List<Widget>? children;
  final Widget? list;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: Material(
        color: const Color(0xF211141B),
        child: SizedBox(
          width: 330,
          height: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 20, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                    ),
                    if (!InputMode.remote)
                      ExcludeFocus(
                        child: IconButton(
                          icon: const Icon(Icons.close_rounded, color: C.dim),
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: list ??
                    ListView(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
                      children: children ?? const [],
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PanelHeading extends StatelessWidget {
  const _PanelHeading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 8),
      child: Text(text.toUpperCase(),
          style: const TextStyle(fontSize: 12, letterSpacing: 1.1, fontWeight: FontWeight.w700, color: C.dim)),
    );
  }
}

class _PanelNote extends StatelessWidget {
  const _PanelNote(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
      child: Text(text, style: const TextStyle(fontSize: 13.5, color: C.dim)),
    );
  }
}

class _PanelRow extends StatelessWidget {
  const _PanelRow({required this.label, required this.selected, required this.onTap, this.autofocus = false});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: TvFocus(
        autofocus: autofocus,
        selected: selected,
        radius: 8,
        color: const Color(0xFF171B24),
        onTap: onTap,
        child: SizedBox(
          height: 38,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14.5, fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
                ),
                if (selected) const Icon(Icons.check_rounded, color: C.accent, size: 18),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PanelChips extends StatelessWidget {
  const _PanelChips({required this.labels, required this.selected, required this.onTap});
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 0, 2, 4),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (var i = 0; i < labels.length; i++)
            TvFocus(
              selected: i == selected,
              radius: 18,
              color: const Color(0xFF171B24),
              onTap: () => onTap(i),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
                child: Text(labels[i],
                    style: TextStyle(fontSize: 13.5, fontWeight: i == selected ? FontWeight.w800 : FontWeight.w500)),
              ),
            ),
        ],
      ),
    );
  }
}

class _DeadMessage extends StatelessWidget {
  const _DeadMessage({required this.text, this.detail = ''});
  final String text;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final shortDetail = detail.length > 110 ? '${detail.substring(0, 110)}…' : detail;
    return Container(
      constraints: const BoxConstraints(maxWidth: 520),
      padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 20),
      decoration: BoxDecoration(color: const Color(0xCC11141B), borderRadius: BorderRadius.circular(14)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline_rounded, color: C.dim, size: 32),
          const SizedBox(height: 10),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(InputMode.remote ? 'Press OK to try again' : 'Tap to try again',
              style: const TextStyle(fontSize: 13.5, color: C.dim)),
          if (shortDetail.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(shortDetail,
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, color: Color(0xFF6B7384))),
          ],
        ],
      ),
    );
  }
}


/// The first time the player is used: a few lines on how to use it (shown once).
class _HintsCard extends StatelessWidget {
  const _HintsCard({required this.live, required this.onClose});
  final bool live;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final remote = InputMode.remote;
    final lines = <(IconData, String)>[
      if (remote) (Icons.radio_button_checked_rounded, t('OK: show the buttons'))
      else (Icons.touch_app_rounded, t('Tap the screen: show the buttons')),
      if (live && remote) (Icons.swap_vert_rounded, t('Up / Down: change channel')),
      if (live && remote) (Icons.swap_horiz_rounded, t('Left: channel list     Right: audio and subtitles')),
      if (!live && remote) (Icons.swap_horiz_rounded, t('Left / Right: jump back / forward')),
      (Icons.closed_caption_rounded, remote
          ? t('Menu key or the subtitles button: audio language and subtitles')
          : t('Subtitles button: audio language and subtitles')),
      if (live && remote) (Icons.star_rounded, t('Hold OK: add the channel to Favourites')),
    ];
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onClose,
        child: Container(
          color: const Color(0xB3000000),
          alignment: Alignment.center,
          child: Container(
            width: 560,
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 20),
            decoration: BoxDecoration(
              color: C.panel,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: const Color(0x33FFFFFF)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t('Quick tips'), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                const SizedBox(height: 14),
                for (final l in lines)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(children: [
                      Icon(l.$1, color: C.accent, size: 22),
                      const SizedBox(width: 14),
                      Expanded(child: Text(l.$2, style: const TextStyle(fontSize: 16, height: 1.3))),
                    ]),
                  ),
                const SizedBox(height: 14),
                Text(remote ? t('Press any key to continue') : t('Tap to continue'),
                    style: const TextStyle(fontSize: 13, color: C.dim)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
