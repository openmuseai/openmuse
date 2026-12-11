import 'dart:convert';
import 'dart:js_interop';

@JS('openMuseCloudTestState')
external set _state(JSString value);
void publishHarnessState(Map<String, Object?> state) =>
    _state = jsonEncode(state).toJS;
