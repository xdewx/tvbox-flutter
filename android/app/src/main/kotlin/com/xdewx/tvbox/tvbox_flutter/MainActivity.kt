package com.xdewx.tvbox.tvbox_flutter

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView

import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            PlaybackViewFactory.TYPE, PlaybackViewFactory(flutterEngine.dartExecutor.binaryMessenger)
        )
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && currentFocus == null) {
            // Otherwise Android can consume the first D-pad press to focus FlutterView.
            findViewById<FlutterView>(FLUTTER_VIEW_ID)?.requestFocus()
        }
    }
}
