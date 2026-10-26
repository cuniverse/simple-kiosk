# Local Windows patches

This directory vendors `flutter_inappwebview_windows` 0.6.0 under its
BSD-3-Clause license.

The Windows implementation passes a valid `EventRegistrationToken` output
pointer when registering the internal `Fetch.requestPaused` DevTools event.
Passing `nullptr` causes WebView2 to return `E_INVALIDARG` (`0x80070057`) on
affected Windows/WebView2 versions.

Creating a Windows view after its widget has been removed no longer publishes
the view or calls setState. Creation failures also complete the pending creation
future so disposal can finish.

Texture and bridge ownership lasts until asynchronous texture unregistration
finishes. Renderer callbacks retain their bridge, and frame notifications do not
capture a destroyed platform view. Capture session Close runs outside the bridge
mutex so pending frame callbacks can finish without a lock cycle.

Regression coverage: `test/webview_creation_race_test.dart` and the standalone
C++17 `test/windows_texture_lifetime_test.cpp` (1,000 deferred releases).
