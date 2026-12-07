import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum SyncTransportMode {
  mock('mock', '纯客户端 Mock 模式'),
  localServer('local_server', '本地 Node 同步后端');

  const SyncTransportMode(this.key, this.label);
  final String key;
  final String label;

  static SyncTransportMode fromKey(String? key) {
    return SyncTransportMode.values.firstWhere(
      (e) => e.key == key,
      orElse: () => SyncTransportMode.mock,
    );
  }
}

class NetworkConfigState {
  const NetworkConfigState({
    this.hasSystemNetwork = true,
    this.systemNetworkType = 'wifi',
    this.simulatedAirplaneMode = false,
    this.transportMode = SyncTransportMode.mock,
    this.serverBaseUrl = 'http://127.0.0.1:8787',
    this.simulateServerFailure = false,
  });

  final bool hasSystemNetwork;
  final String systemNetworkType;
  final bool simulatedAirplaneMode;
  final SyncTransportMode transportMode;
  final String serverBaseUrl;
  final bool simulateServerFailure;

  bool get isOffline => simulatedAirplaneMode || !hasSystemNetwork;

  String get effectiveNetworkType => isOffline ? 'offline' : systemNetworkType;

  NetworkConfigState copyWith({
    bool? hasSystemNetwork,
    String? systemNetworkType,
    bool? simulatedAirplaneMode,
    SyncTransportMode? transportMode,
    String? serverBaseUrl,
    bool? simulateServerFailure,
  }) {
    return NetworkConfigState(
      hasSystemNetwork: hasSystemNetwork ?? this.hasSystemNetwork,
      systemNetworkType: systemNetworkType ?? this.systemNetworkType,
      simulatedAirplaneMode:
          simulatedAirplaneMode ?? this.simulatedAirplaneMode,
      transportMode: transportMode ?? this.transportMode,
      serverBaseUrl: serverBaseUrl ?? this.serverBaseUrl,
      simulateServerFailure:
          simulateServerFailure ?? this.simulateServerFailure,
    );
  }
}

class NetworkController extends StateNotifier<NetworkConfigState> {
  NetworkController(this._prefs, {Connectivity? connectivity})
      : _connectivity = connectivity,
        super(
          NetworkConfigState(
            simulatedAirplaneMode:
                _prefs.getBool(_kSimOfflineKey) ?? false,
            transportMode: SyncTransportMode.fromKey(
              _prefs.getString(_kTransportModeKey),
            ),
            serverBaseUrl:
                _prefs.getString(_kServerUrlKey) ?? 'http://127.0.0.1:8787',
            simulateServerFailure:
                _prefs.getBool(_kSimFailureKey) ?? false,
          ),
        ) {
    _initConnectivity();
  }

  static const _kSimOfflineKey = 'lexi_sim_airplane_mode';
  static const _kTransportModeKey = 'lexi_transport_mode';
  static const _kServerUrlKey = 'lexi_server_base_url';
  static const _kSimFailureKey = 'lexi_sim_server_failure';

  final SharedPreferences _prefs;
  final Connectivity? _connectivity;
  StreamSubscription<List<ConnectivityResult>>? _sub;
  final List<void Function()> _reconnectCallbacks = [];

  void addOnReconnectListener(void Function() cb) {
    _reconnectCallbacks.add(cb);
  }

  Future<void> _initConnectivity() async {
    final conn = _connectivity;
    if (conn == null) return;
    try {
      final results = await conn.checkConnectivity();
      _applyConnectivity(results);
      _sub = conn.onConnectivityChanged.listen(_applyConnectivity);
    } catch (_) {
      // Keep default online state in headless test environments.
    }
  }

  void _applyConnectivity(List<ConnectivityResult> results) {
    final wasOffline = state.isOffline;
    final hasNet = results.isNotEmpty &&
        !results.every((r) => r == ConnectivityResult.none);
    String type = 'offline';
    if (results.contains(ConnectivityResult.wifi)) {
      type = 'wifi';
    } else if (results.contains(ConnectivityResult.mobile)) {
      type = 'cellular';
    } else if (results.contains(ConnectivityResult.ethernet)) {
      type = 'ethernet';
    } else if (hasNet) {
      type = 'other';
    }
    state = state.copyWith(hasSystemNetwork: hasNet, systemNetworkType: type);
    if (wasOffline && !state.isOffline) {
      for (final cb in _reconnectCallbacks) {
        cb();
      }
    }
  }

  Future<void> setSimulatedAirplaneMode(bool value) async {
    final wasOffline = state.isOffline;
    state = state.copyWith(simulatedAirplaneMode: value);
    await _prefs.setBool(_kSimOfflineKey, value);
    if (wasOffline && !state.isOffline) {
      for (final cb in _reconnectCallbacks) {
        cb();
      }
    }
  }

  Future<void> setTransportMode(SyncTransportMode mode) async {
    state = state.copyWith(transportMode: mode);
    await _prefs.setString(_kTransportModeKey, mode.key);
  }

  Future<void> setServerBaseUrl(String url) async {
    final cleaned = url.trim().replaceAll(RegExp(r'/$'), '');
    if (cleaned.isEmpty) return;
    state = state.copyWith(serverBaseUrl: cleaned);
    await _prefs.setString(_kServerUrlKey, cleaned);
  }

  Future<void> setSimulateServerFailure(bool value) async {
    state = state.copyWith(simulateServerFailure: value);
    await _prefs.setBool(_kSimFailureKey, value);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
