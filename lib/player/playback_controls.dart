import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class PlaybackControls extends StatefulWidget {
  const PlaybackControls({
    super.key,
    required this.position,
    required this.duration,
    required this.seekable,
    required this.playing,
    required this.onSeek,
    required this.onToggle,
  });

  final Duration position;
  final Duration duration;
  final bool seekable;
  final bool playing;
  final ValueChanged<Duration> onSeek;
  final VoidCallback? onToggle;

  @override
  State<PlaybackControls> createState() => _PlaybackControlsState();
}

class _PlaybackControlsState extends State<PlaybackControls> {
  double? _previewMs;

  bool get _canSeek => widget.seekable && widget.duration.inMilliseconds > 0;
  int get _end => widget.duration.inMilliseconds;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_remoteKey);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_remoteKey);
    super.dispose();
  }

  KeyEventResult _remoteKey(KeyEvent event) {
    if (ModalRoute.of(context)?.isCurrent != true || event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      _seek(
        widget.position.inMilliseconds +
            (key == LogicalKeyboardKey.arrowRight ? 10000 : -10000),
      );
    } else if (key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent) widget.onToggle?.call();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  void didUpdateWidget(PlaybackControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_canSeek) _previewMs = null;
  }

  void _seek(int ms) {
    if (_canSeek) widget.onSeek(Duration(milliseconds: ms.clamp(0, _end)));
  }

  String _time(Duration time) =>
      '${time.inMinutes}:${time.inSeconds.remainder(60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final position = widget.position.inMilliseconds;
    final value = (_previewMs ?? position.toDouble()).clamp(
      0.0,
      _canSeek ? _end.toDouble() : 0.0,
    );
    final elapsed = _previewMs == null
        ? widget.position
        : Duration(milliseconds: value.round());
    return Row(
      children: [
        IconButton(
          autofocus: true,
          tooltip: widget.playing ? '暂停' : '继续',
          onPressed: widget.onToggle,
          icon: Icon(widget.playing ? Icons.pause : Icons.play_arrow),
        ),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${_time(elapsed)} / ${widget.duration > Duration.zero ? _time(widget.duration) : '--:--'}',
              ),
              ExcludeFocus(
                child: Slider(
                  value: value,
                  max: _canSeek ? _end.toDouble() : 1,
                  semanticFormatterCallback: (ms) =>
                      _time(Duration(milliseconds: ms.round())),
                  onChanged: _canSeek
                      ? (ms) => setState(() => _previewMs = ms)
                      : null,
                  onChangeEnd: _canSeek
                      ? (ms) {
                          setState(() => _previewMs = null);
                          _seek(ms.round());
                        }
                      : null,
                ),
              ),
              if (!_canSeek) const Text('不可跳转'),
            ],
          ),
        ),
        IconButton(
          tooltip: '关闭',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
      ],
    );
  }
}
