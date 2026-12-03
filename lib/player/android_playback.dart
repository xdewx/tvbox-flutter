import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../domain/models.dart';
import 'playback_controls.dart';

class AndroidPlayback extends StatefulWidget {
  const AndroidPlayback(this.address, {super.key});
  final PlaybackAddress address;
  @override
  State<AndroidPlayback> createState() => _AndroidPlaybackState();
}

class _AndroidPlaybackState extends State<AndroidPlayback>
    with WidgetsBindingObserver {
  MethodChannel? _channel;
  Duration _position = Duration.zero, _duration = Duration.zero;
  bool _seekable = false,
      _playing = false,
      _firstFrame = false,
      _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) unawaited(_command('pause'));
  }

  Future<void> _command(String name, [int? value]) async {
    try {
      await _channel?.invokeMethod<void>(name, value);
    } on PlatformException {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _attach(int id) {
    if (!mounted) return;
    final channel = MethodChannel('tvbox/playback/$id');
    _channel = channel;
    channel.setMethodCallHandler((call) async {
      if (!mounted || call.method != 'state') return;
      final data = call.arguments as Map<Object?, Object?>;
      setState(() {
        _position = Duration(milliseconds: data['position'] as int);
        _duration = Duration(milliseconds: data['duration'] as int? ?? 0);
        _playing = data['playing'] == true;
        _seekable = data['seekable'] == true;
        _firstFrame = data['firstFrame'] == true;
        _failed = data['failed'] == true;
      });
    });
    unawaited(_command('start'));
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Stack(
            fit: StackFit.expand,
            children: [
              PlatformViewLink(
                viewType: 'tvbox/playback',
                surfaceFactory: (context, controller) => AndroidViewSurface(
                  controller: controller as AndroidViewController,
                  gestureRecognizers:
                      const <Factory<OneSequenceGestureRecognizer>>{},
                  hitTestBehavior: PlatformViewHitTestBehavior.transparent,
                ),
                onCreatePlatformView: (params) {
                  final controller =
                      PlatformViewsService.initExpensiveAndroidView(
                        id: params.id,
                        viewType: params.viewType,
                        layoutDirection: Directionality.of(context),
                        creationParamsCodec: const StandardMessageCodec(),
                        creationParams: {
                          'uri': widget.address.uri.toString(),
                          'headers': widget.address.headers,
                        },
                      );
                  controller.addOnPlatformViewCreatedListener(
                    params.onPlatformViewCreated,
                  );
                  controller.addOnPlatformViewCreatedListener(_attach);
                  unawaited(controller.create());
                  return controller;
                },
              ),
              if (_failed)
                const Center(child: Text('播放失败，请检查媒体或网络'))
              else if (!_firstFrame)
                const Center(child: CircularProgressIndicator()),
            ],
          ),
        ),
      ),
      PlaybackControls(
        position: _position,
        duration: _duration,
        playing: _playing,
        seekable: _seekable && !_failed,
        onSeek: (target) => _command('seek', target.inMilliseconds),
        onToggle: _failed ? null : () => _command('toggle'),
      ),
    ],
  );
}
