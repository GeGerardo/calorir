import 'package:flutter/services.dart';

const _display = EventChannel('calorir/display_rotation');
const _systemBars = MethodChannel('calorir/viewfinder');

Stream<int> get androidDisplayTurns => _display
    .receiveBroadcastStream()
    .where((value) => value is int)
    .cast<int>()
    .distinct();

Future<void> setAndroidImmersive(bool enabled) =>
    _systemBars.invokeMethod<void>('setImmersive', enabled);
