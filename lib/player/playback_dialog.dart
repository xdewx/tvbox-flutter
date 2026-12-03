import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../domain/models.dart';
import 'playback_controls.dart';
import 'android_playback.dart';

class PlaybackDialog extends StatelessWidget {
  const PlaybackDialog({super.key, required this.address});
  final PlaybackAddress address;
  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(12),
    clipBehavior: Clip.antiAlias,
    child: Platform.isAndroid
        ? AndroidPlayback(address)
        : _PlaybackSession(address),
  );
}

class _PlaybackSession extends StatefulWidget {
  const _PlaybackSession(this.address);
  final PlaybackAddress address;
  @override
  State<_PlaybackSession> createState() => _PlaybackSessionState();
}

class _PlaybackSessionState extends State<_PlaybackSession> {
  late final _player = Player();
  late final _video = VideoController(_player);
  final _subscriptions = <StreamSubscription<Object?>>[];
  bool _firstFrame = false;
  bool _seekable = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    final streams = _player.stream;
    for (final stream in <Stream<Object?>>[
      streams.position,
      streams.duration,
      streams.playing,
    ]) {
      _subscriptions.add(
        stream.listen((_) {
          if (mounted) setState(() {});
        }),
      );
    }
    _subscriptions.add(streams.error.listen((_) => _fail()));
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      await _video.platform.future;
      if (!mounted) return;
      final native = _player.platform;
      if (native is NativePlayer) {
        await native.observeProperty('seekable', (value) async {
          if (mounted) setState(() => _seekable = value == 'yes');
        });
      }
      if (!mounted) return;
      await _player.open(
        Media(
          widget.address.uri.toString(),
          httpHeaders: widget.address.headers,
        ),
      );
      await _video.waitUntilFirstFrameRendered;
      if (mounted) setState(() => _firstFrame = true);
    } catch (_) {
      _fail();
    }
  }

  void _fail() {
    if (mounted && !_failed) setState(() => _failed = true);
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = _player.state;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Video(controller: _video, controls: NoVideoControls),
                if (_failed)
                  const Center(child: Text('播放失败，请检查媒体或设备解码支持'))
                else if (!_firstFrame)
                  const Center(child: CircularProgressIndicator()),
              ],
            ),
          ),
        ),
        PlaybackControls(
          position: state.position,
          duration: state.duration,
          seekable: !_failed && _seekable,
          playing: state.playing,
          onSeek: _player.seek,
          onToggle: _failed ? null : _player.playOrPause,
        ),
      ],
    );
  }
}
