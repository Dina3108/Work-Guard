import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Connects to a Firebase Realtime Database (RTDB) via REST + Server-Sent Events
/// (SSE) so live ESP32/Arduino telemetry pushed from another laptop appears
/// in the mobile app without requiring native `google-services.json` setup.
class FirebaseTelemetryProvider extends ChangeNotifier {
  static const String _prefsUrlKey = 'workguard_firebase_rtdb_url';
  static const String _prefsPathKey = 'workguard_firebase_rtdb_path';
  static const String _prefsAuthKey = 'workguard_firebase_rtdb_auth';

  /// Pre-configured for Firebase project `work-guard-f54e7`.
  /// Can also be overridden inside the app via the Dashboard "Config" button.
  static const String defaultDatabaseUrl = 'https://work-guard-f54e7-default-rtdb.firebaseio.com';

  /// Empty nodePath listens at root `/.json` so `Workers`, `Machine`, `Safety`,
  /// and `telemetry` are all received together.
  static const String defaultNodePath = '';

  String _databaseUrl = defaultDatabaseUrl;
  String _nodePath = defaultNodePath;
  String _authToken = '';

  bool _isConnected = false;
  bool _isConnecting = false;
  String? _lastError;
  DateTime? _lastUpdatedAt;
  int _consecutiveFailures = 0;

  Map<String, dynamic>? _latestPayload;
  Map<String, dynamic>? _remoteLocation;
  final Map<String, Map<String, dynamic>> _workerPayloads = {};
  final Map<String, dynamic> _cachedRootState = {};
  String? _lastRawSnapshotJson;
  bool _wasRfidPresent = false;
  Map<String, dynamic>? _pendingRfidPopup;

  http.Client? _sseClient;
  http.Client? _pollClient;
  StreamSubscription<String>? _sseSubscription;
  Timer? _pollTimer;
  Timer? _reconnectTimer;
  bool _disposed = false;

  FirebaseTelemetryProvider() {
    _loadConfigAndStart();
  }

  String get databaseUrl => _databaseUrl;
  String get nodePath => _nodePath;
  String get authToken => _authToken;
  bool get isConfigured => _databaseUrl.trim().isNotEmpty;
  bool get isConnected => _isConnected;
  bool get isConnecting => _isConnecting;
  String? get lastError => _lastError;
  DateTime? get lastUpdatedAt => _lastUpdatedAt;

  Map<String, dynamic>? get latestPayload => _latestPayload;
  Map<String, dynamic>? get remoteLocation => _remoteLocation;
  Map<String, Map<String, dynamic>> get workerPayloads => Map.unmodifiable(_workerPayloads);
  Map<String, dynamic>? get pendingRfidPopup => _pendingRfidPopup;

  void clearPendingRfidPopup() {
    _pendingRfidPopup = null;
  }

  Future<void> _loadConfigAndStart() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedUrl = prefs.getString(_prefsUrlKey);
      final savedPath = prefs.getString(_prefsPathKey);
      final savedAuth = prefs.getString(_prefsAuthKey);

      if (savedUrl != null && savedUrl.trim().isNotEmpty) {
        _databaseUrl = _normalizeBaseUrl(savedUrl);
      }
      if (savedPath != null && savedPath.trim() != 'telemetry') {
        _nodePath = savedPath.trim();
      } else {
        _nodePath = defaultNodePath;
      }
      if (savedAuth != null) {
        _authToken = savedAuth.trim();
      }
    } catch (e) {
      debugPrint('FirebaseTelemetryProvider prefs load error: $e');
    }

    if (isConfigured) {
      await connect();
    } else {
      notifyListeners();
    }
  }

  Future<void> configure({
    required String databaseUrl,
    String nodePath = defaultNodePath,
    String authToken = '',
  }) async {
    _databaseUrl = _normalizeBaseUrl(databaseUrl);
    _nodePath = nodePath.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    _authToken = authToken.trim();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsUrlKey, _databaseUrl);
      await prefs.setString(_prefsPathKey, _nodePath);
      await prefs.setString(_prefsAuthKey, _authToken);
    } catch (e) {
      debugPrint('FirebaseTelemetryProvider prefs save error: $e');
    }

    await disconnect();
    if (isConfigured) {
      await connect();
    } else {
      notifyListeners();
    }
  }

  String _normalizeBaseUrl(String raw) {
    var url = raw.trim();
    if (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    if (url.isNotEmpty && !url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'https://$url';
    }
    return url;
  }

  Uri _buildEndpointUri() {
    final base = _normalizeBaseUrl(_databaseUrl);
    final cleanPath = _nodePath.replaceAll(RegExp(r'^/+|/+$'), '');
    final urlStr = cleanPath.isEmpty ? '$base/.json' : '$base/$cleanPath.json';
    final uri = Uri.parse(urlStr);
    if (_authToken.isNotEmpty) {
      return uri.replace(queryParameters: {'auth': _authToken});
    }
    return uri;
  }

  Future<void> connect() async {
    if (!isConfigured || _disposed) return;

    await disconnect(clearData: false);
    _isConnecting = true;
    _consecutiveFailures = 0;
    _lastError = null;
    notifyListeners();

    _pollClient ??= http.Client();
    await fetchOnce();
    _startSseStream();
    _pollTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!_disposed && isConfigured) {
        fetchOnce(silent: true);
      }
    });
  }

  Future<void> fetchOnce({bool silent = false}) async {
    if (!isConfigured || _disposed) return;
    try {
      _pollClient ??= http.Client();
      final response = await _pollClient!.get(_buildEndpointUri()).timeout(const Duration(seconds: 12));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final wasConnected = _isConnected;
        final wasConnecting = _isConnecting;
        final hadError = _lastError != null;
        _consecutiveFailures = 0;
        _isConnected = true;
        _isConnecting = false;
        _lastError = null;
        final body = response.body.trim();
        final dataChanged = body.isNotEmpty && body != 'null' && body != _lastRawSnapshotJson;
        if (dataChanged) {
          _lastRawSnapshotJson = body;
          _ingestRawJson(jsonDecode(body));
        }
        if (dataChanged || !wasConnected || wasConnecting || hadError || !silent) {
          notifyListeners();
        }
      } else {
        _consecutiveFailures++;
        if (_consecutiveFailures >= 3 || !silent) {
          final changed = _isConnected || _isConnecting || _lastError == null;
          _isConnected = false;
          _isConnecting = false;
          _lastError = 'HTTP ${response.statusCode}: ${response.reasonPhrase ?? 'Firebase error'}';
          if (!silent || changed) notifyListeners();
        }
      }
    } catch (e) {
      _consecutiveFailures++;
      if (_consecutiveFailures >= 3 || !silent) {
        final changed = _isConnected || _isConnecting || _lastError == null;
        _isConnected = false;
        _isConnecting = false;
        _lastError = 'Connection error: $e';
        if (!silent || changed) notifyListeners();
      }
    }
  }

  Future<void> _startSseStream() async {
    if (!isConfigured || _disposed) return;
    try {
      _sseClient?.close();
      _sseClient = http.Client();
      final request = http.Request('GET', _buildEndpointUri());
      request.headers['Accept'] = 'text/event-stream';
      request.headers['Cache-Control'] = 'no-cache';

      final streamedResponse = await _sseClient!.send(request).timeout(const Duration(seconds: 10));
      if (streamedResponse.statusCode < 200 || streamedResponse.statusCode >= 300) {
        return;
      }

      _isConnected = true;
      _isConnecting = false;
      _lastError = null;
      notifyListeners();

      String currentEvent = 'put';
      _sseSubscription = streamedResponse.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          if (_disposed) return;
          if (line.startsWith('event:')) {
            currentEvent = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            final dataStr = line.substring(5).trim();
            if (dataStr.isEmpty || dataStr == 'null') return;
            if (currentEvent == 'put' || currentEvent == 'patch') {
              // On root SSE patch/put events, fetch full snapshot if partial path
              try {
                final decoded = jsonDecode(dataStr);
                if (decoded is Map && decoded.containsKey('data')) {
                  final path = decoded['path']?.toString() ?? '/';
                  final inner = decoded['data'];
                  if (path == '/' && inner is Map) {
                    final incoming = Map<String, dynamic>.from(inner);
                    if (currentEvent == 'put') {
                      _cachedRootState
                        ..clear()
                        ..addAll(incoming);
                    } else {
                      _deepMerge(_cachedRootState, incoming);
                    }
                    _ingestRawJson(_cachedRootState);
                    notifyListeners();
                  } else {
                    fetchOnce(silent: true);
                  }
                }
              } catch (e) {
                debugPrint('Firebase SSE parse error: $e');
              }
            }
          }
        },
        onError: (e) {
          debugPrint('Firebase SSE stream error: $e');
          _scheduleReconnect();
        },
        onDone: () {
          if (!_disposed && isConfigured) {
            _scheduleReconnect();
          }
        },
        cancelOnError: false,
      );
    } catch (e) {
      debugPrint('Firebase SSE init error (falling back to polling): $e');
    }
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 5), () {
      if (!_disposed && isConfigured) {
        _startSseStream();
      }
    });
  }

  void _deepMerge(Map<String, dynamic> target, Map<String, dynamic> source) {
    for (final entry in source.entries) {
      if (entry.value is Map && target[entry.key] is Map) {
        final nestedTarget = Map<String, dynamic>.from(target[entry.key] as Map);
        _deepMerge(nestedTarget, Map<String, dynamic>.from(entry.value as Map));
        target[entry.key] = nestedTarget;
      } else {
        target[entry.key] = entry.value;
      }
    }
  }

  /// Accepts:
  /// 1. Root WorkGuard schema: `{ "Workers": {...}, "Machine": {...}, "Safety": {...} }`
  /// 2. Single telemetry object (flat or with nested `sensors`)
  /// 3. Map of worker IDs -> telemetry objects (e.g. `{"W-1": {...}, "W-2": {...}}`)
  void _ingestRawJson(dynamic raw) {
    if (raw is! Map) return;
    final map = Map<String, dynamic>.from(raw);

    // 1. Check for WorkGuard root schema: Workers / Machine / Safety / Location
    if (map.containsKey('Machine') ||
        map.containsKey('Workers') ||
        map.containsKey('Safety') ||
        map.containsKey('Location')) {
      _deepMerge(_cachedRootState, map);
      final machine = _cachedRootState['Machine'] is Map
          ? Map<String, dynamic>.from(_cachedRootState['Machine'] as Map)
          : <String, dynamic>{};
      final safety = _cachedRootState['Safety'] is Map
          ? Map<String, dynamic>.from(_cachedRootState['Safety'] as Map)
          : <String, dynamic>{};
      final workers = _cachedRootState['Workers'] is Map
          ? Map<String, dynamic>.from(_cachedRootState['Workers'] as Map)
          : <String, dynamic>{};
      final locationRoot = _cachedRootState['Location'] is Map
          ? Map<String, dynamic>.from(_cachedRootState['Location'] as Map)
          : <String, dynamic>{};

      if (locationRoot.isNotEmpty) {
        Map<String, dynamic>? locMap;
        if (locationRoot['lat'] != null && locationRoot['lon'] != null) {
          locMap = locationRoot;
        } else {
          for (final entry in locationRoot.entries) {
            if (entry.value is Map) {
              final candidate = Map<String, dynamic>.from(entry.value as Map);
              if (candidate['lat'] != null && candidate['lon'] != null) {
                locMap = candidate;
                break;
              }
            }
          }
        }
        if (locMap != null) {
          _remoteLocation = {
            'lat': (locMap['lat'] as num).toDouble(),
            'lon': (locMap['lon'] as num).toDouble(),
            'accuracy': locMap['accuracy'],
            'updated_at': locMap['updated_at'],
          };
        }
      }

      String workerId = 'Worker_01';
      Map<String, dynamic> workerData = {};
      if (workers.isNotEmpty) {
        final firstEntry = workers.entries.first;
        workerId = firstEntry.key.toString();
        if (firstEntry.value is Map) {
          workerData = Map<String, dynamic>.from(firstEntry.value as Map);
        }
      }

      final rfidPresent = workerData['RFID_Present'] == true ||
          workerData['Status']?.toString().toLowerCase() == 'yes';

      if (rfidPresent && !_wasRfidPresent) {
        _pendingRfidPopup = {
          'uid': workerData['UID']?.toString() ?? '49:9E:2E:06',
          'name': (workerData['Name'] != null && workerData['Name'].toString() != 'None')
              ? workerData['Name'].toString()
              : 'Zayan',
          'zone': workerData['Zone']?.toString() ?? 'Zone 1',
          'access': workerData['Access']?.toString() ?? 'Granted',
        };
      }
      _wasRfidPresent = rfidPresent;

      final normalized = {
        'worker_id': workerId,
        'timestamp': DateTime.now().toIso8601String(),
        'sensors': {
          'temperature': machine['Temperature'] ?? machine['ObjectTemperature'],
          'ambient_temperature': machine['AmbientTemperature'],
          'gas_value': machine['Gas'],
          'current': machine['Current'],
          'machine_status': machine['Status'],
          'distance_cm': machine['Distance'],
          if (machine['Battery'] != null) 'battery': machine['Battery'],
        },
        'rfid': {
          'present': rfidPresent,
          'status': rfidPresent ? 'Yes' : 'No',
          'uid': workerData['UID'] ?? 'None',
          'name': workerData['Name'] ?? 'None',
          'zone': workerData['Zone'] ?? 'Zone 1',
          'access': workerData['Access'] ?? 'No',
        },
        'safety': {
          'sos': safety['SOS'] == true,
          'alert': safety['Alert'] ?? 'None',
        },
        'raw': map,
      };

      _workerPayloads[workerId] = normalized;
      _latestPayload = normalized;
      _lastUpdatedAt = DateTime.now();
      return;
    }

    // 2. Check for single reading
    final looksLikeSingleReading = map.containsKey('sensors') ||
        map.containsKey('temperature') ||
        map.containsKey('temp') ||
        map.containsKey('gas_value') ||
        map.containsKey('gas') ||
        map.containsKey('distance_cm') ||
        map.containsKey('distance');

    if (looksLikeSingleReading) {
      final normalized = _normalizeReading(map, fallbackWorkerId: map['worker_id']?.toString() ?? 'W-1');
      final wId = normalized['worker_id'].toString();
      _workerPayloads[wId] = normalized;
      _latestPayload = normalized;
      _lastUpdatedAt = DateTime.now();
      return;
    }

    // 3. Map of worker IDs -> telemetry objects (e.g. under /telemetry)
    Map<String, dynamic>? newest;
    for (final entry in map.entries) {
      if (entry.value is Map) {
        final child = Map<String, dynamic>.from(entry.value as Map);
        final normalized = _normalizeReading(child, fallbackWorkerId: entry.key.toString());
        final wId = normalized['worker_id'].toString();
        _workerPayloads[wId] = normalized;
        newest = normalized;
      }
    }
    if (newest != null) {
      _latestPayload = newest;
      _lastUpdatedAt = DateTime.now();
    }
  }

  Map<String, dynamic> _normalizeReading(Map<String, dynamic> raw, {required String fallbackWorkerId}) {
    final sensorsRaw = raw['sensors'] is Map
        ? Map<String, dynamic>.from(raw['sensors'] as Map)
        : raw;

    dynamic pick(List<String> keys) {
      for (final k in keys) {
        if (sensorsRaw[k] != null) return sensorsRaw[k];
        if (raw[k] != null) return raw[k];
      }
      return null;
    }

    final temp = pick(['temperature', 'temp', 'temp_c', 'Temperature', 'ObjectTemperature']);
    final ambientTemp = pick(['ambient_temperature', 'AmbientTemperature']);
    final gas = pick(['gas_value', 'gas', 'gas_ppm', 'mq2', 'mq135', 'Gas']);
    final dist = pick(['distance_cm', 'distance', 'ultrasonic_cm']);
    final current = pick(['current', 'Current']);
    final battery = pick(['battery', 'bat', 'battery_pct']);
    final heartRate = pick(['heart_rate', 'bpm', 'hr']);
    final humidity = pick(['humidity', 'hum']);

    return {
      'worker_id': (raw['worker_id'] ?? raw['workerId'] ?? fallbackWorkerId).toString(),
      'timestamp': raw['timestamp'] ?? raw['updated_at'] ?? DateTime.now().toIso8601String(),
      'sensors': {
        'temperature': temp,
        if (ambientTemp != null) 'ambient_temperature': ambientTemp,
        'gas_value': gas,
        'distance_cm': dist,
        if (current != null) 'current': current,
        if (battery != null) 'battery': battery,
        if (heartRate != null) 'heart_rate': heartRate,
        if (humidity != null) 'humidity': humidity,
      },
      'raw': raw,
    };
  }

  Future<void> disconnect({bool clearData = true}) async {
    _pollTimer?.cancel();
    _pollTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _sseSubscription?.cancel();
    _sseSubscription = null;
    _sseClient?.close();
    _sseClient = null;
    _pollClient?.close();
    _pollClient = null;
    _isConnected = false;
    _isConnecting = false;
    if (clearData) {
      _latestPayload = null;
      _workerPayloads.clear();
    }
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _pollTimer?.cancel();
    _reconnectTimer?.cancel();
    _sseSubscription?.cancel();
    _sseClient?.close();
    _pollClient?.close();
    super.dispose();
  }
}
