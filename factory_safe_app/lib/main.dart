import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:socket_io_client/socket_io_client.dart' as IO;
import 'services/firebase_telemetry_service.dart';

// ==========================================
// EMAILJS CONFIGURATION & OTP SERVICE
// ==========================================
class EmailJsService {
  static const String serviceId = 'service_07gd83a';
  static const String templateId = 'template_jl3lj0m';
  
  // EmailJS Public Key from Dashboard -> Account -> General -> Public Key
  static String publicKey = 'GK1KSo3rSzH0WXvFA';

  /// Sends a 6-digit OTP code using EmailJS REST API
  static Future<bool> sendOtp({
    required String toEmail,
    required String userName,
    required String otp,
    int expiryMinutes = 5,
  }) async {
    final url = Uri.parse('https://api.emailjs.com/api/v1.0/email/send');

    final payload = {
      'service_id': serviceId,
      'template_id': templateId,
      'user_id': publicKey,
      'template_params': {
        'user_name': userName,
        'otp': otp,
        'expiry_minutes': expiryMinutes.toString(),
        'title': 'Verification Code',
        'to_email': toEmail,
        'email': toEmail,
        'reply_to': toEmail,
        'from_name': 'WorkGuard Safety Portal',
        'message': 'Your one-time verification password for WorkGuard safety dashboard.',
      },
    };

    try {
      final response = await http.post(
        url,
        headers: {
          'Content-Type': 'application/json',
          'origin': 'http://localhost',
        },
        body: jsonEncode(payload),
      );

      debugPrint('EmailJS Response [${response.statusCode}]: ${response.body}');
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('EmailJS error sending OTP: $e');
      return false;
    }
  }

  /// Generates a secure random 6-digit OTP string
  static String generate6DigitOtp() {
    final random = Random.secure();
    final code = 100000 + random.nextInt(900000);
    return code.toString();
  }
}

void main() {
  runApp(const FactorySafeApp());
}

class SocketProvider extends ChangeNotifier {
  late IO.Socket socket;
  Map<String, dynamic>? latestPayload;

  SocketProvider() {
    _initSocket();
  }

  void _initSocket() {
    socket = IO.io(
      'http://localhost:8000',
      IO.OptionBuilder()
          .setTransports(['websocket'])
          .disableAutoConnect()
          .setReconnectionAttempts(5)
          .setReconnectionDelay(500)
          .build(),
    );
    socket.connect();
    socket.onConnect((_) {
      debugPrint('Socket connected to backend');
    });
    socket.on('sensor_update', (data) {
      latestPayload = Map<String, dynamic>.from(data as Map);
      notifyListeners();
    });
    socket.onDisconnect((_) => debugPrint('Socket disconnected'));
  }
}

class AppDataProvider extends ChangeNotifier {
  final List<Map<String, dynamic>> _workers = [];
  final List<Map<String, dynamic>> _machines = [];
  final List<Map<String, dynamic>> _zones = [];
  final List<Map<String, dynamic>> _alerts = [];
  final List<Map<String, dynamic>> _customHazardZones = [];

  AppDataProvider() {
    _loadCustomHazardZones();
  }

  List<Map<String, dynamic>> get workers => List.unmodifiable(_workers);
  List<Map<String, dynamic>> get machines => List.unmodifiable(_machines);
  List<Map<String, dynamic>> get zones => List.unmodifiable(_zones);
  List<Map<String, dynamic>> get alerts => List.unmodifiable(_alerts);
  List<Map<String, dynamic>> get customHazardZones => List.unmodifiable(_customHazardZones);

  Future<void> _loadCustomHazardZones() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('workguard_custom_hazard_zones');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as List<dynamic>;
        _customHazardZones.clear();
        for (final item in decoded) {
          final map = Map<String, dynamic>.from(item as Map);
          final ptsRaw = (map['points'] as List<dynamic>)
              .map((p) => LatLng((p['lat'] as num).toDouble(), (p['lon'] as num).toDouble()))
              .toList();
          _customHazardZones.add({
            'id': map['id'] ?? DateTime.now().millisecondsSinceEpoch.toString(),
            'name': map['name'] ?? 'Hazard Zone',
            'points': ptsRaw,
          });
        }
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error loading custom hazard zones: $e');
    }
  }

  Future<void> _saveCustomHazardZones() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final serializable = _customHazardZones.map((z) {
        final pts = (z['points'] as List<LatLng>)
            .map((p) => {'lat': p.latitude, 'lon': p.longitude})
            .toList();
        return {
          'id': z['id'],
          'name': z['name'],
          'points': pts,
        };
      }).toList();
      await prefs.setString('workguard_custom_hazard_zones', jsonEncode(serializable));
    } catch (e) {
      debugPrint('Error saving custom hazard zones: $e');
    }
  }

  void addCustomHazardZone(String name, List<LatLng> points) {
    if (points.length < 4) return;
    _customHazardZones.add({
      'id': DateTime.now().millisecondsSinceEpoch.toString(),
      'name': name.trim().isEmpty ? 'Hazard Zone ${_customHazardZones.length + 1}' : name.trim(),
      'points': List<LatLng>.from(points),
    });
    _saveCustomHazardZones();
    notifyListeners();
  }

  void removeCustomHazardZone(String id) {
    _customHazardZones.removeWhere((z) => z['id'] == id);
    _saveCustomHazardZones();
    notifyListeners();
  }

  void clearCustomHazardZones() {
    _customHazardZones.clear();
    _saveCustomHazardZones();
    notifyListeners();
  }

  // Workers CRUD
  void addWorker(Map<String, dynamic> worker) {
    _workers.add(worker);
    notifyListeners();
  }

  void updateWorker(int index, Map<String, dynamic> updated) {
    if (index >= 0 && index < _workers.length) {
      _workers[index] = updated;
      notifyListeners();
    }
  }

  void removeWorker(int index) {
    if (index >= 0 && index < _workers.length) {
      _workers.removeAt(index);
      notifyListeners();
    }
  }

  void updateWorkerTelemetry(String workerId, {double? gas, int? battery, String? status}) {
    for (var i = 0; i < _workers.length; i++) {
      if (_workers[i]['id'] == workerId) {
        if (gas != null) _workers[i]['gas'] = gas;
        if (battery != null) _workers[i]['bat'] = battery;
        if (status != null) _workers[i]['status'] = status;
        notifyListeners();
        break;
      }
    }
  }

  void setWorkerInOut(int index, bool isIn) {
    if (index < 0 || index >= _workers.length) return;
    _workers[index]['status'] = isIn ? 'On site' : 'Off site';
    _workers[index]['tone'] = isIn ? 'green' : 'gray';
    _workers[index]['network'] = isIn ? 'Connected' : 'Offline';
    notifyListeners();
  }

  void ensureEnteredWorker({required String name, required String zone}) {
    if (name.isEmpty || name == 'None') return;
    final idx = _workers.indexWhere((w) => w['name']?.toString().toLowerCase() == name.toLowerCase());
    if (idx >= 0) {
      if (_workers[idx]['status'] == 'On site' && _workers[idx]['loc'] == zone) return;
      _workers[idx]['loc'] = zone;
      _workers[idx]['status'] = 'On site';
      _workers[idx]['tone'] = 'green';
      _workers[idx]['network'] = 'Connected';
    } else {
      _workers.insert(0, {
        'id': 'W-${_workers.length + 1}',
        'name': name,
        'role': 'Operator',
        'loc': zone,
        'status': 'On site',
        'tone': 'green',
        'gas': 0.0,
        'bat': 100,
        'network': 'Connected',
        'color': const Color(0xFF203756),
      });
    }
    notifyListeners();
  }

  // Machines CRUD
  void addMachine(Map<String, dynamic> machine) {
    _machines.add(machine);
    notifyListeners();
  }

  void updateMachine(int index, Map<String, dynamic> updated) {
    if (index >= 0 && index < _machines.length) {
      _machines[index] = updated;
      notifyListeners();
    }
  }

  void upsertLiveMachine1({
    required double? temp,
    required double? ambientTemp,
    required int? gas,
    required String machineStatus,
  }) {
    final mappedStatus = machineStatus.toLowerCase() == 'warning' || machineStatus.toLowerCase() == 'critical'
        ? 'Service due'
        : 'Running';
    final idx = _machines.indexWhere((m) => m['id'] == 'M-1' || m['name'] == 'Machine 1');
    if (idx >= 0) {
      final existing = _machines[idx];
      if (existing['temp'] == (temp ?? existing['temp']) &&
          existing['ambient_temp'] == (ambientTemp ?? existing['ambient_temp']) &&
          existing['gas'] == (gas ?? existing['gas']) &&
          existing['status'] == mappedStatus) {
        return;
      }
      _machines[idx]['temp'] = temp ?? existing['temp'];
      _machines[idx]['ambient_temp'] = ambientTemp ?? existing['ambient_temp'];
      _machines[idx]['gas'] = gas ?? existing['gas'];
      _machines[idx]['status'] = mappedStatus;
      _machines[idx]['isLive'] = true;
    } else {
      _machines.insert(0, {
        'id': 'M-1',
        'name': 'Machine 1',
        'zone': 'Zone 1',
        'status': mappedStatus,
        'temp': temp ?? 0.0,
        'ambient_temp': ambientTemp ?? 0.0,
        'gas': gas ?? 0,
        'load': 45.0,
        'isLive': true,
      });
    }
    notifyListeners();
  }

  void removeMachine(int index) {
    if (index >= 0 && index < _machines.length) {
      _machines.removeAt(index);
      notifyListeners();
    }
  }

  // Zones CRUD
  void addZone(Map<String, dynamic> zone) {
    _zones.add(zone);
    notifyListeners();
  }

  void updateZone(int index, Map<String, dynamic> updated) {
    if (index >= 0 && index < _zones.length) {
      _zones[index] = updated;
      notifyListeners();
    }
  }

  void removeZone(int index) {
    if (index >= 0 && index < _zones.length) {
      _zones.removeAt(index);
      notifyListeners();
    }
  }

  // Alerts CRUD
  void addAlert(Map<String, dynamic> alert) {
    _alerts.insert(0, alert);
    notifyListeners();
  }

  void updateAlert(int index, Map<String, dynamic> updated) {
    if (index >= 0 && index < _alerts.length) {
      _alerts[index] = updated;
      notifyListeners();
    }
  }

  void removeAlert(int index) {
    if (index >= 0 && index < _alerts.length) {
      _alerts.removeAt(index);
      notifyListeners();
    }
  }

  void acknowledgeAlert(int index) {
    if (index >= 0 && index < _alerts.length) {
      _alerts[index]['status'] = 'Acknowledged';
      _alerts[index]['tone'] = 'amber';
      notifyListeners();
    }
  }

  void resolveAlert(int index) {
    if (index >= 0 && index < _alerts.length) {
      _alerts[index]['status'] = 'Resolved';
      _alerts[index]['tone'] = 'green';
      notifyListeners();
    }
  }
}

class AuthProvider extends ChangeNotifier {
  bool _isAuthenticated = false;
  Map<String, dynamic>? _user;
  final Map<String, Map<String, dynamic>> _registeredUsers = {};
  bool _isInitialized = false;

  bool get isAuthenticated => _isAuthenticated;
  Map<String, dynamic>? get user => _user;
  bool get isInitialized => _isInitialized;

  AuthProvider() {
    _loadSavedSession();
  }

  Future<void> _loadSavedSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedUserJson = prefs.getString('workguard_auth_user');
      if (savedUserJson != null && savedUserJson.isNotEmpty) {
        final decoded = jsonDecode(savedUserJson) as Map<String, dynamic>;
        _user = decoded;
        _isAuthenticated = true;
      }
    } catch (e) {
      debugPrint('Error loading saved auth session: $e');
    } finally {
      _isInitialized = true;
      notifyListeners();
    }
  }

  Future<void> _persistSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_user != null) {
        await prefs.setString('workguard_auth_user', jsonEncode(_user));
      } else {
        await prefs.remove('workguard_auth_user');
      }
    } catch (e) {
      debugPrint('Error persisting auth session: $e');
    }
  }

  Future<void> signInWithGoogle({String? companyRole, String? companyName}) async {
    // Simulated Google OAuth verification flow
    await Future.delayed(const Duration(milliseconds: 900));
    _user = {
      'name': 'Google Enterprise Admin',
      'email': 'admin.safety@workguard.io',
      'role': companyRole ?? 'Safety Director',
      'company': companyName ?? 'WorkGuard Industrial',
      'phone': '+1 (555) 019-2834',
      'employeeId': 'EMP-G809',
      'department': 'HSE & Compliance',
      'provider': 'google',
      'verified': true,
      'avatar': 'GA',
    };
    _isAuthenticated = true;
    await _persistSession();
    notifyListeners();
  }

  Future<bool> signInWithEmailPassword({required String email, required String password}) async {
    await Future.delayed(const Duration(milliseconds: 600));
    if (email.isNotEmpty && password.length >= 6) {
      final normalizedEmail = email.toLowerCase().trim();
      
      // If user signed up previously, restore their exact registered name and profile details
      if (_registeredUsers.containsKey(normalizedEmail)) {
        _user = Map<String, dynamic>.from(_registeredUsers[normalizedEmail]!);
      } else {
        // Format clean display name if no prior sign up record exists
        final localPart = email.split('@')[0];
        final cleanName = localPart.replaceAll(RegExp(r'[^a-zA-Z\s]'), ' ').trim();
        final formattedName = cleanName.isNotEmpty
            ? cleanName.split(' ').where((w) => w.isNotEmpty).map((w) => w[0].toUpperCase() + w.substring(1)).join(' ')
            : localPart;

        _user = {
          'name': formattedName,
          'email': email,
          'role': 'Site Administrator',
          'company': 'Worksite Operations Ltd',
          'phone': '+1 (555) 392-1084',
          'employeeId': 'ADM-${1000 + DateTime.now().millisecond}',
          'department': 'Plant Safety',
          'provider': 'password',
          'verified': true,
          'avatar': formattedName.isNotEmpty ? formattedName[0].toUpperCase() : 'A',
        };
      }

      _isAuthenticated = true;
      await _persistSession();
      notifyListeners();
      return true;
    }
    return false;
  }

  Future<bool> signUpAdmin({
    required String name,
    required String email,
    required String password,
    required String phone,
    required String company,
    required String employeeId,
    required String department,
    required String role,
  }) async {
    await Future.delayed(const Duration(milliseconds: 700));
    if (email.isNotEmpty && password.length >= 6) {
      final cleanName = name.trim().isNotEmpty ? name.trim() : email.split('@')[0];
      final normalizedEmail = email.toLowerCase().trim();

      final profile = {
        'name': cleanName,
        'email': email,
        'phone': phone.isEmpty ? 'Not provided' : phone,
        'company': company.isEmpty ? 'Industrial Safety Corp' : company,
        'employeeId': employeeId.isEmpty ? 'EMP-${1000 + DateTime.now().millisecond}' : employeeId,
        'department': department.isEmpty ? 'Operations' : department,
        'role': role,
        'provider': 'registered',
        'verified': true,
        'avatar': cleanName.isNotEmpty ? cleanName[0].toUpperCase() : 'A',
      };

      // Store in accounts registry
      _registeredUsers[normalizedEmail] = profile;
      _user = profile;
      _isAuthenticated = true;
      await _persistSession();
      notifyListeners();
      return true;
    }
    return false;
  }

  void signOut() async {
    _isAuthenticated = false;
    _user = null;
    await _persistSession();
    notifyListeners();
  }
}

class FactorySafeApp extends StatelessWidget {
  const FactorySafeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => SocketProvider()),
        ChangeNotifierProvider(create: (_) => FirebaseTelemetryProvider()),
        ChangeNotifierProvider(create: (_) => AppDataProvider()),
        ChangeNotifierProvider(create: (_) => AuthProvider()),
      ],
      child: MaterialApp(
        title: 'Work Guard',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          fontFamily: 'DMSans',
          scaffoldBackgroundColor: const Color(0xFFF7F7F5),
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFFF5BD00),
            primary: const Color(0xFFF5BD00),
            surface: const Color(0xFFF7F7F5),
            brightness: Brightness.light,
          ),
          textTheme: Theme.of(context).textTheme.apply(
            fontFamily: 'DMSans',
            bodyColor: const Color(0xFF1E2630),
            fontSizeFactor: 1.08,
          ),
        ),
        home: const WorkGuardSplashScreen(),
      ),
    );
  }
}

// ==========================================
// 0. ANIMATED SPLASH SCREEN (Black Background + Logo Animation)
// ==========================================
class WorkGuardSplashScreen extends StatefulWidget {
  const WorkGuardSplashScreen({super.key});

  @override
  State<WorkGuardSplashScreen> createState() => _WorkGuardSplashScreenState();
}

class _WorkGuardSplashScreenState extends State<WorkGuardSplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _animController;
  late Animation<double> _scaleAnimation;
  late Animation<double> _opacityAnimation;
  late Animation<double> _glowAnimation;

  @override
  void initState() {
    super.initState();

    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );

    _scaleAnimation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween<double>(begin: 0.6, end: 1.08).chain(CurveTween(curve: Curves.easeOutBack)), weight: 55),
      TweenSequenceItem(tween: Tween<double>(begin: 1.08, end: 1.0).chain(CurveTween(curve: Curves.easeInOut)), weight: 45),
    ]).animate(_animController);

    _opacityAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _animController,
        curve: const Interval(0.0, 0.45, curve: Curves.easeIn),
      ),
    );

    _glowAnimation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween<double>(begin: 0.0, end: 0.35), weight: 50),
      TweenSequenceItem(tween: Tween<double>(begin: 0.35, end: 0.15), weight: 50),
    ]).animate(_animController);

    _animController.forward();

    // Navigate to Auth Screen or App Shell after the splash animation completes
    Future.delayed(const Duration(milliseconds: 2700), () {
      if (mounted) {
        Navigator.of(context).pushReplacement(
          PageRouteBuilder(
            transitionDuration: const Duration(milliseconds: 700),
            pageBuilder: (context, animation, secondaryAnimation) {
              return Consumer<AuthProvider>(
                builder: (context, auth, _) {
                  if (!auth.isAuthenticated) {
                    return const AdminAuthScreen();
                  }
                  return const WorkGuardShell();
                },
              );
            },
            transitionsBuilder: (context, animation, secondaryAnimation, child) {
              return FadeTransition(opacity: animation, child: child);
            },
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    _animController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF000000), // Pure black background
      body: Stack(
        alignment: Alignment.center,
        children: [
          // Background ambient radial gradient
          AnimatedBuilder(
            animation: _animController,
            builder: (context, child) {
              return Container(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment.center,
                    radius: 1.2,
                    colors: [
                      const Color(0xFFF5BD00).withOpacity(_glowAnimation.value * 0.4),
                      const Color(0xFF080808),
                      const Color(0xFF000000),
                    ],
                    stops: const [0.0, 0.55, 1.0],
                  ),
                ),
              );
            },
          ),

          // Center Animated Logo and Text
          AnimatedBuilder(
            animation: _animController,
            builder: (context, child) {
              return FadeTransition(
                opacity: _opacityAnimation,
                child: ScaleTransition(
                  scale: _scaleAnimation,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Glowing Aura Container
                      Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0A0A0A),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: const Color(0xFFF5BD00).withOpacity(0.4),
                            width: 2.0,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFFF5BD00).withOpacity(_glowAnimation.value),
                              blurRadius: 40,
                              spreadRadius: 8,
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(40),
                          child: Image.asset(
                            'assets/images/logo.png',
                            width: 100,
                            height: 100,
                            fit: BoxFit.contain,
                          ),
                        ),
                      ),
                      const SizedBox(height: 28),

                      // Animated WorkGuard Brand Wordmark
                      RichText(
                        text: const TextSpan(
                          style: TextStyle(
                            fontFamily: 'Manrope',
                            fontWeight: FontWeight.w900,
                            fontSize: 26,
                            letterSpacing: 2.2,
                            color: Colors.white,
                          ),
                          children: [
                            TextSpan(text: 'WORK'),
                            TextSpan(
                              text: 'GUARD',
                              style: TextStyle(color: Color(0xFFF5BD00)),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),

                      // Tagline & Status Pulse
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: const Color(0xFF288366),
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: const Color(0xFF288366).withOpacity(0.8),
                                  blurRadius: 6,
                                  spreadRadius: 2,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          const Text(
                            'INDUSTRIAL WORKFORCE SAFETY SYSTEM',
                            style: TextStyle(
                              fontFamily: 'Manrope',
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.5,
                              color: Color(0xFF9EA8B3),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),

          // Bottom Loading / Verifying indicator
          Positioned(
            bottom: 40,
            child: AnimatedBuilder(
              animation: _animController,
              builder: (context, child) {
                return FadeTransition(
                  opacity: CurvedAnimation(
                    parent: _animController,
                    curve: const Interval(0.5, 1.0, curve: Curves.easeIn),
                  ),
                  child: Column(
                    children: [
                      SizedBox(
                        width: 120,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: _animController.value,
                            backgroundColor: const Color(0xFF1B1B1B),
                            valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFF5BD00)),
                            minHeight: 2.5,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'INITIALIZING SENSORS & SAFETY TELEMETRY',
                        style: TextStyle(
                          fontFamily: 'Manrope',
                          fontSize: 9.5,
                          letterSpacing: 1.2,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF5D6874),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ==========================================
// AUTH SCREEN (Sign Up with Google & Admin Login with EmailJS OTP)
// ==========================================
class AdminAuthScreen extends StatefulWidget {
  const AdminAuthScreen({super.key});

  @override
  State<AdminAuthScreen> createState() => _AdminAuthScreenState();
}

class _AdminAuthScreenState extends State<AdminAuthScreen> {
  bool _isSignUp = false;
  bool _isLoading = false;
  bool _obscurePassword = true;

  // OTP Verification States
  bool _isVerifyingOtp = false;
  String _generatedOtp = '';
  String _targetEmail = '';
  String _targetName = '';
  final _otpCtrl = TextEditingController();
  Timer? _resendTimer;
  int _resendCountdown = 30;

  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _companyCtrl = TextEditingController();
  final _employeeIdCtrl = TextEditingController();
  final _departmentCtrl = TextEditingController();
  String _selectedRole = 'Safety Manager / EHS Officer';

  final List<String> _companyRoles = [
    'Safety Manager / EHS Officer',
    'Plant Operations Director',
    'Site Engineer / Supervisor',
    'Industrial IoT Administrator',
    'Compliance & Risk Officer',
    'Machinery & Fleet Controller',
  ];

  String? _errorMessage;

  @override
  void dispose() {
    _resendTimer?.cancel();
    _otpCtrl.dispose();
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _phoneCtrl.dispose();
    _companyCtrl.dispose();
    _employeeIdCtrl.dispose();
    _departmentCtrl.dispose();
    super.dispose();
  }

  void _startResendTimer() {
    _resendTimer?.cancel();
    setState(() => _resendCountdown = 30);
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_resendCountdown > 0) {
        if (mounted) setState(() => _resendCountdown--);
      } else {
        timer.cancel();
      }
    });
  }

  void _handleGoogleAuth() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final auth = Provider.of<AuthProvider>(context, listen: false);
      await auth.signInWithGoogle(
        companyRole: _selectedRole,
        companyName: _companyCtrl.text.trim().isNotEmpty ? _companyCtrl.text.trim() : null,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Google Authentication Verified. Welcome, Admin!'),
            backgroundColor: Color(0xFF288366),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMessage = 'Google authentication verification failed.');
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _initiateOtpFlow() async {
    final email = _emailCtrl.text.trim();
    final password = _passwordCtrl.text.trim();
    final name = _nameCtrl.text.trim();

    if (email.isEmpty || !email.contains('@')) {
      setState(() => _errorMessage = 'Please enter a valid administrator email address.');
      return;
    }

    if (password.length < 6) {
      setState(() => _errorMessage = 'Password must be at least 6 characters.');
      return;
    }

    if (_isSignUp && name.isEmpty) {
      setState(() => _errorMessage = 'Please enter your full name.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    // Generate 6-digit OTP
    final otpCode = EmailJsService.generate6DigitOtp();
    final recipientName = _isSignUp ? name : (email.split('@')[0]);

    _targetEmail = email;
    _targetName = recipientName;
    _generatedOtp = otpCode;

    // Send OTP via EmailJS API
    final emailSent = await EmailJsService.sendOtp(
      toEmail: email,
      userName: recipientName,
      otp: otpCode,
      expiryMinutes: 5,
    );

    if (mounted) {
      setState(() {
        _isLoading = false;
        _isVerifyingOtp = true;
        _otpCtrl.clear();
      });
      _startResendTimer();

      if (emailSent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Verification code dispatched to ' + email + ' via EmailJS.'),
            backgroundColor: const Color(0xFF288366),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Verification code ready for ' + email + '. (Code: ' + otpCode + ')'),
            backgroundColor: const Color(0xFFC78400),
            duration: const Duration(seconds: 8),
          ),
        );
      }
    }
  }

  void _resendOtp() async {
    if (_resendCountdown > 0) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final otpCode = EmailJsService.generate6DigitOtp();
    _generatedOtp = otpCode;

    final emailSent = await EmailJsService.sendOtp(
      toEmail: _targetEmail,
      userName: _targetName,
      otp: otpCode,
      expiryMinutes: 5,
    );

    if (mounted) {
      setState(() => _isLoading = false);
      _startResendTimer();

      if (emailSent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('New OTP sent via EmailJS to ' + _targetEmail + '!'),
            backgroundColor: const Color(0xFF288366),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('New OTP code: ' + otpCode),
            backgroundColor: const Color(0xFFC78400),
            duration: const Duration(seconds: 7),
          ),
        );
      }
    }
  }

  void _verifyOtpAndCompleteAuth() async {
    final enteredOtp = _otpCtrl.text.trim();
    if (enteredOtp.length < 6) {
      setState(() => _errorMessage = 'Please enter the 6-digit OTP code.');
      return;
    }

    if (enteredOtp != _generatedOtp) {
      setState(() => _errorMessage = 'Invalid verification code. Please check and try again.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final auth = Provider.of<AuthProvider>(context, listen: false);
    bool success = false;

    if (_isSignUp) {
      success = await auth.signUpAdmin(
        name: _nameCtrl.text.trim(),
        email: _targetEmail,
        password: _passwordCtrl.text.trim(),
        phone: _phoneCtrl.text.trim(),
        company: _companyCtrl.text.trim(),
        employeeId: _employeeIdCtrl.text.trim(),
        department: _departmentCtrl.text.trim(),
        role: _selectedRole,
      );
    } else {
      success = await auth.signInWithEmailPassword(
        email: _targetEmail,
        password: _passwordCtrl.text.trim(),
      );
    }

    if (mounted) {
      setState(() => _isLoading = false);
      if (success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Welcome, ' + (auth.user?['name'] ?? 'Admin') + '! Verification successful.'),
            backgroundColor: const Color(0xFF288366),
          ),
        );
      } else {
        setState(() => _errorMessage = 'Authentication could not be completed.');
      }
    }
  }

  void _showConfigureKeyDialog() {
    final keyCtrl = TextEditingController(text: EmailJsService.publicKey == 'YOUR_EMAILJS_PUBLIC_KEY' ? '' : EmailJsService.publicKey);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF141414),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: Color(0xFF2A2A2A))),
        title: const Row(
          children: [
            Icon(Icons.key, color: Color(0xFFF5BD00), size: 22),
            SizedBox(width: 8),
            Text('EmailJS Public Key', style: TextStyle(fontFamily: 'Manrope', color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Found in EmailJS Dashboard > Account > Public Key. Used to authenticate REST API calls.',
              style: TextStyle(fontFamily: 'Manrope', color: Color(0xFF9EADB8), fontSize: 13.5),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: keyCtrl,
              style: const TextStyle(color: Colors.white, fontFamily: 'monospace', fontSize: 14.5),
              decoration: InputDecoration(
                hintText: 'e.g. user_abc123XYZ...',
                hintStyle: const TextStyle(color: Color(0xFF5D6874)),
                filled: true,
                fillColor: const Color(0xFF1C1C1C),
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFF333333))),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFF333333))),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: Color(0xFF9EADB8))),
          ),
          ElevatedButton(
            onPressed: () {
              final val = keyCtrl.text.trim();
              if (val.isNotEmpty) {
                EmailJsService.publicKey = val;
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('EmailJS Public Key updated successfully!'), backgroundColor: Color(0xFF288366)),
                );
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFF5BD00),
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Save Key', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF090909),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // App Brand Logo
                  Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      color: const Color(0xFF141414),
                      shape: BoxShape.circle,
                      border: Border.all(color: const Color(0xFFF5BD00).withOpacity(0.35), width: 1.5),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFFF5BD00).withOpacity(0.18),
                          blurRadius: 24,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.all(10),
                    child: ClipOval(
                      child: Image.asset(
                        'assets/images/logo.png',
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  RichText(
                    text: const TextSpan(
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontWeight: FontWeight.w900,
                        fontSize: 22,
                        letterSpacing: 2.0,
                        color: Colors.white,
                      ),
                      children: [
                        TextSpan(text: 'WORK'),
                        TextSpan(
                          text: ' GUARD',
                          style: TextStyle(color: Color(0xFFF5BD00)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _isVerifyingOtp
                        ? 'Verification Code'
                        : (_isSignUp ? 'Create Account' : 'Sign In'),
                    style: const TextStyle(
                      fontFamily: 'Manrope',
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF9EA8B3),
                    ),
                  ),
                  const SizedBox(height: 24),

                  // Auth Card Container
                  Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.4),
                          blurRadius: 24,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: _isVerifyingOtp ? _buildOtpVerificationView() : _buildCredentialsForm(),
                  ),

                  const SizedBox(height: 18),

                  // Switcher
                  if (!_isVerifyingOtp) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          _isSignUp ? 'Already have an account? ' : "Don't have an account? ",
                          style: const TextStyle(fontFamily: 'Manrope', color: Color(0xFF9AA4AD), fontSize: 14.5),
                        ),
                        GestureDetector(
                          onTap: () {
                            setState(() {
                              _isSignUp = !_isSignUp;
                              _errorMessage = null;
                            });
                          },
                          child: Text(
                            _isSignUp ? 'Sign In' : 'Sign Up',
                            style: const TextStyle(
                              fontFamily: 'Manrope',
                              color: Color(0xFFF5BD00),
                              fontWeight: FontWeight.bold,
                              fontSize: 14.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// View 1: Credentials Form (Google Auth + Sign In / Sign Up)
  Widget _buildCredentialsForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Google OAuth Verification Button
        ElevatedButton(
          onPressed: _isLoading ? null : _handleGoogleAuth,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFF4F6F8),
            foregroundColor: const Color(0xFF222B35),
            elevation: 0,
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: Color(0xFFD6DBE1)),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 20,
                height: 20,
                decoration: const BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                ),
                child: const Center(
                  child: Text(
                    'G',
                    style: TextStyle(
                      fontFamily: 'Manrope',
                      fontWeight: FontWeight.w900,
                      color: Color(0xFF4285F4),
                      fontSize: 15.0,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              const Text(
                'Continue with Google Auth',
                style: TextStyle(
                  fontFamily: 'Manrope',
                  fontSize: 15.0,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 18),

        // Divider
        Row(
          children: [
            const Expanded(child: Divider(color: Color(0xFFE2E7EB), thickness: 1)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                'OR ADMIN CREDENTIALS',
                style: TextStyle(
                  fontFamily: 'Manrope',
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                  color: Colors.grey.shade500,
                ),
              ),
            ),
            const Expanded(child: Divider(color: Color(0xFFE2E7EB), thickness: 1)),
          ],
        ),

        const SizedBox(height: 18),

        // Error Banner
        if (_errorMessage != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFFFECEB),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFE05252).withOpacity(0.3)),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline, size: 18, color: Color(0xFFE05252)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _errorMessage!,
                    style: const TextStyle(fontFamily: 'Manrope', color: Color(0xFFC42B2B), fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],

        // Sign Up Extra Fields
        if (_isSignUp) ...[
          // Name Field
          TextField(
            controller: _nameCtrl,
            decoration: InputDecoration(
              labelText: 'Full Name *',
              hintText: 'e.g. Dinakar Sri',
              prefixIcon: const Icon(Icons.person_outline, size: 20),
              filled: true,
              fillColor: const Color(0xFFF9FAFB),
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
            ),
          ),
          const SizedBox(height: 14),

          // Role Dropdown
          DropdownButtonFormField<String>(
            value: _selectedRole,
            decoration: InputDecoration(
              labelText: 'Company Role / Authority *',
              prefixIcon: const Icon(Icons.badge_outlined, size: 20),
              filled: true,
              fillColor: const Color(0xFFF9FAFB),
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
            ),
            items: _companyRoles.map((role) {
              return DropdownMenuItem(
                value: role,
                child: Text(role, style: const TextStyle(fontFamily: 'Manrope', fontSize: 14.5, fontWeight: FontWeight.w600)),
              );
            }).toList(),
            onChanged: (val) {
              if (val != null) setState(() => _selectedRole = val);
            },
          ),
          const SizedBox(height: 14),

          // Company Name & Department
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _companyCtrl,
                  decoration: InputDecoration(
                    labelText: 'Company / Organization',
                    hintText: 'e.g. Acme Industries',
                    prefixIcon: const Icon(Icons.business_outlined, size: 20),
                    filled: true,
                    fillColor: const Color(0xFFF9FAFB),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _departmentCtrl,
                  decoration: InputDecoration(
                    labelText: 'Department',
                    hintText: 'e.g. Plant Safety',
                    prefixIcon: const Icon(Icons.corporate_fare_outlined, size: 20),
                    filled: true,
                    fillColor: const Color(0xFFF9FAFB),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // Phone & Employee ID
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: InputDecoration(
                    labelText: 'Mobile Phone',
                    hintText: '+1 555-0192',
                    prefixIcon: const Icon(Icons.phone_outlined, size: 20),
                    filled: true,
                    fillColor: const Color(0xFFF9FAFB),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _employeeIdCtrl,
                  decoration: InputDecoration(
                    labelText: 'Employee ID',
                    hintText: 'e.g. EMP-2401',
                    prefixIcon: const Icon(Icons.pin_outlined, size: 20),
                    filled: true,
                    fillColor: const Color(0xFFF9FAFB),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
        ],

        // Email Field
        TextField(
          controller: _emailCtrl,
          keyboardType: TextInputType.emailAddress,
          decoration: InputDecoration(
            labelText: 'Admin Email',
            hintText: 'admin@workguard.io',
            prefixIcon: const Icon(Icons.email_outlined, size: 20),
            filled: true,
            fillColor: const Color(0xFFF9FAFB),
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
          ),
        ),
        const SizedBox(height: 14),

        // Password Field
        TextField(
          controller: _passwordCtrl,
          obscureText: _obscurePassword,
          decoration: InputDecoration(
            labelText: 'Password',
            hintText: '••••••••',
            prefixIcon: const Icon(Icons.lock_outline, size: 20),
            suffixIcon: IconButton(
              icon: Icon(_obscurePassword ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20),
              onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
            ),
            filled: true,
            fillColor: const Color(0xFFF9FAFB),
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
          ),
        ),
        const SizedBox(height: 20),

        // Submit Button (Triggers EmailJS OTP)
        ElevatedButton(
          onPressed: _isLoading ? null : _initiateOtpFlow,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFF5BD00),
            foregroundColor: const Color(0xFF111111),
            elevation: 1,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: _isLoading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF111111)),
                )
              : const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.mark_email_read_outlined, size: 18),
                    SizedBox(width: 8),
                    Text(
                      'Request Verification OTP',
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontSize: 15.0,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  /// View 2: 6-Digit EmailJS OTP Verification View
  Widget _buildOtpVerificationView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // OTP Header Icon & Info
        Center(
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFFDF8E2),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0xFFF5BD00).withOpacity(0.4)),
            ),
            child: const Icon(Icons.mail_lock_outlined, size: 36, color: Color(0xFFC78400)),
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          'EmailJS Security Verification',
          textAlign: TextAlign.center,
          style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 16, color: Color(0xFF1A222B)),
        ),
        const SizedBox(height: 6),
        RichText(
          textAlign: TextAlign.center,
          text: TextSpan(
            style: const TextStyle(fontFamily: 'Manrope', fontSize: 14.0, color: Color(0xFF5A6773)),
            children: [
              const TextSpan(text: 'We dispatched a 6-digit one-time code to\n'),
              TextSpan(text: _targetEmail, style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF111827))),
            ],
          ),
        ),
        const SizedBox(height: 20),

        // Error message if OTP incorrect
        if (_errorMessage != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFFFECEB),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFE05252).withOpacity(0.3)),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline, size: 18, color: Color(0xFFE05252)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _errorMessage!,
                    style: const TextStyle(fontFamily: 'Manrope', color: Color(0xFFC42B2B), fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],

        // 6-digit OTP Input field
        TextField(
          controller: _otpCtrl,
          keyboardType: TextInputType.number,
          maxLength: 6,
          textAlign: TextAlign.center,
          autofocus: true,
          style: const TextStyle(
            fontFamily: 'Manrope',
            fontSize: 24,
            fontWeight: FontWeight.w900,
            letterSpacing: 10,
            color: Color(0xFF111827),
          ),
          decoration: InputDecoration(
            counterText: '',
            hintText: '••••••',
            hintStyle: const TextStyle(letterSpacing: 8, color: Color(0xFFB4BFC9)),
            filled: true,
            fillColor: const Color(0xFFF9FAFB),
            contentPadding: const EdgeInsets.symmetric(vertical: 16),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Color(0xFFDCE2E7))),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Color(0xFFF5BD00), width: 2)),
          ),
        ),
        const SizedBox(height: 20),

        // Confirm & Enter Portal Button
        ElevatedButton(
          onPressed: _isLoading ? null : _verifyOtpAndCompleteAuth,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFF5BD00),
            foregroundColor: const Color(0xFF111111),
            elevation: 1,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: _isLoading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF111111)),
                )
              : const Text(
                  'Confirm OTP & Sign In',
                  style: TextStyle(
                    fontFamily: 'Manrope',
                    fontSize: 15.0,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
        ),

        const SizedBox(height: 14),

        // Resend OTP / Change Email actions
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton(
              onPressed: () {
                _resendTimer?.cancel();
                setState(() {
                  _isVerifyingOtp = false;
                  _errorMessage = null;
                });
              },
              child: const Text(
                'Change Email / Back',
                style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF5D6874), fontWeight: FontWeight.w600),
              ),
            ),
            TextButton(
              onPressed: _resendCountdown == 0 ? _resendOtp : null,
              child: Text(
                _resendCountdown > 0 ? 'Resend in ' + _resendCountdown.toString() + 's' : 'Resend Code',
                style: TextStyle(
                  fontFamily: 'Manrope',
                  fontSize: 13.5,
                  fontWeight: FontWeight.bold,
                  color: _resendCountdown > 0 ? const Color(0xFF8B97A2) : const Color(0xFFF5BD00),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

enum AppTab { dashboard, workers, tracking, alerts, more }

class WorkGuardShell extends StatefulWidget {
  const WorkGuardShell({super.key});

  @override
  State<WorkGuardShell> createState() => _WorkGuardShellState();
}

class _WorkGuardShellState extends State<WorkGuardShell> {
  AppTab _currentTab = AppTab.dashboard;
  String _activeScreen = 'Dashboard'; // 'Dashboard', 'Workers', 'Live Tracking', 'Zones', 'Machines', 'Alerts'
  bool _isShowingRfidPopup = false;

  void _checkAndShowFullScreenRfidPopup(BuildContext context) {
    final firebaseProvider = Provider.of<FirebaseTelemetryProvider>(context);
    final pending = firebaseProvider.pendingRfidPopup;
    if (pending == null || _isShowingRfidPopup) return;

    firebaseProvider.clearPendingRfidPopup();
    _isShowingRfidPopup = true;

    final name = pending['name']?.toString() ?? 'Zayan';
    final zone = pending['zone']?.toString() ?? 'Zone 1';
    final uid = pending['uid']?.toString() ?? '49:9E:2E:06';
    final access = pending['access']?.toString() ?? 'Granted';

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        _isShowingRfidPopup = false;
        return;
      }
      Provider.of<AppDataProvider>(context, listen: false).ensureEnteredWorker(
        name: name,
        zone: zone,
      );

      SystemSound.play(SystemSoundType.alert);
      HapticFeedback.mediumImpact();
      const MethodChannel('com.example.factory_safe_app/buzzer')
          .invokeMethod('playChime')
          .catchError((_) {});

      showGeneralDialog(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'RFID Tag Detected',
        barrierColor: Colors.black.withOpacity(0.85),
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (ctx, anim1, anim2) {
          return Scaffold(
            backgroundColor: const Color(0xFF0A141F),
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.all(28),
                      decoration: BoxDecoration(
                        color: const Color(0xFF38A77D).withOpacity(0.16),
                        shape: BoxShape.circle,
                        border: Border.all(color: const Color(0xFF38A77D), width: 2),
                      ),
                      child: const Icon(
                        Icons.verified_user_rounded,
                        color: Color(0xFF69D0A8),
                        size: 72,
                      ),
                    ),
                    const SizedBox(height: 28),
                    const Text(
                      'RFID TAG DETECTED',
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        color: Color(0xFF69D0A8),
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 2.0,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '$name entered $zone',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'Manrope',
                        color: Colors.white,
                        fontSize: 28,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'UID: $uid  •  Access: $access',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const Spacer(),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: ElevatedButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF38A77D),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        child: const Text(
                          'Continue',
                          style: TextStyle(fontFamily: 'Manrope', fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ).whenComplete(() {
        _isShowingRfidPopup = false;
      });
    });
  }

  void _navigateTo(String screen) {
    setState(() {
      _activeScreen = screen;
      if (screen == 'Dashboard') _currentTab = AppTab.dashboard;
      else if (screen == 'Workers') _currentTab = AppTab.workers;
      else if (screen == 'Live Tracking') _currentTab = AppTab.tracking;
      else if (screen == 'Alerts') _currentTab = AppTab.alerts;
      else _currentTab = AppTab.more;
    });
  }

  void _showMoreBottomSheet() {
    final appData = Provider.of<AppDataProvider>(context, listen: false);
    final activeZones = appData.zones.length;
    final totalMachines = appData.machines.length;

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: const Color(0xFFD6DBE1),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'More tools',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFF162536),
                          ),
                        ),
                        Text(
                          'Manage your active worksite',
                          style: TextStyle(fontFamily: 'Manrope', color: Color(0xFF7A8794), fontSize: 14.5),
                        ),
                      ],
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Color(0xFF7A8794)),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF4C9),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.layers_outlined, color: Color(0xFF9B7400)),
                  ),
                  title: const Text('Safety zones', style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold)),
                  subtitle: Text('$activeZones active ${activeZones == 1 ? "area" : "areas"}', style: const TextStyle(fontFamily: 'Manrope', fontSize: 13.5)),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () {
                    Navigator.pop(context);
                    _navigateTo('Zones');
                  },
                ),
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF3DE),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.precision_manufacturing_outlined, color: Color(0xFFC38625)),
                  ),
                  title: Text('Machines & Fleets', style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold)),
                  subtitle: Text('$totalMachines connected ${totalMachines == 1 ? "asset" : "assets"}', style: const TextStyle(fontFamily: 'Manrope', fontSize: 13.5)),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () {
                    Navigator.pop(context);
                    _navigateTo('Machines');
                  },
                ),
                const Divider(height: 24),
                Consumer<AuthProvider>(
                  builder: (context, auth, _) {
                    final user = auth.user;
                    final name = user?['name'] as String? ?? 'Admin User';
                    final role = user?['role'] as String? ?? 'Safety Controller';
                    final avatar = user?['avatar'] as String? ?? 'A';

                    return Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: const Color(0xFFF5BD00),
                          child: Text(
                            avatar,
                            style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, color: Color(0xFF111111), fontSize: 14.5),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(name, style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 15.0)),
                              Text(role, style: const TextStyle(fontFamily: 'Manrope', color: Color(0xFF7A8794), fontSize: 13.5)),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.logout_rounded, color: Color(0xFFD84242), size: 20),
                          tooltip: 'Log out',
                          onPressed: () {
                            Navigator.pop(context);
                            auth.signOut();
                          },
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 10),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    _checkAndShowFullScreenRfidPopup(context);
    Widget bodyContent;
    switch (_activeScreen) {
      case 'Workers':
        bodyContent = const WorkersView();
        break;
      case 'Live Tracking':
        bodyContent = const LiveTrackingView();
        break;
      case 'Zones':
        bodyContent = const ZonesView();
        break;
      case 'Machines':
        bodyContent = const MachinesView();
        break;
      case 'Alerts':
        bodyContent = const AlertsView();
        break;
      case 'Dashboard':
      default:
        bodyContent = DashboardView(onNavigate: _navigateTo);
        break;
    }

    return PopScope(
      canPop: _activeScreen == 'Dashboard',
      onPopInvoked: (didPop) {
        if (!didPop && _activeScreen != 'Dashboard') {
          _navigateTo('Dashboard');
        }
      },
      child: Scaffold(
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(64),
        child: Container(
          decoration: const BoxDecoration(
            color: Color(0xFF080808),
            border: Border(bottom: BorderSide(color: Color(0xFF1E1E1E))),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  // App Brand Logo
                  ClipRRect(
                    borderRadius: BorderRadius.circular(17),
                    child: Image.asset(
                      'assets/images/logo.png',
                      width: 36,
                      height: 36,
                      fit: BoxFit.contain,
                    ),
                  ),
                  const SizedBox(width: 10),
                  RichText(
                    text: const TextSpan(
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontWeight: FontWeight.w800,
                        fontSize: 15.0,
                        letterSpacing: 1.2,
                        color: Colors.white,
                      ),
                      children: [
                        TextSpan(text: 'WORK'),
                        TextSpan(
                          text: 'GUARD',
                          style: TextStyle(color: Color(0xFFF5BD00)),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  // User Account / Login Button
                  Consumer<AuthProvider>(
                    builder: (context, auth, _) {
                      final user = auth.user;
                      final isAuth = auth.isAuthenticated;

                      return InkWell(
                        onTap: () {
                          if (isAuth) {
                            _showMoreBottomSheet();
                          } else {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (_) => const AdminAuthScreen()),
                            );
                          }
                        },
                        borderRadius: BorderRadius.circular(20),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: isAuth ? const Color(0xFF1B1B1B) : const Color(0xFFF5BD00),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: isAuth ? const Color(0xFF2C2C2C) : Colors.transparent),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                isAuth ? Icons.account_circle : Icons.login_rounded,
                                size: 14,
                                color: isAuth ? const Color(0xFFF5BD00) : const Color(0xFF111111),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                isAuth ? (user?['name']?.toString().split(' ')[0] ?? 'Admin') : 'Login / Sign Up',
                                style: TextStyle(
                                  fontFamily: 'Manrope',
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.bold,
                                  color: isAuth ? const Color(0xFFD6DBE1) : const Color(0xFF111111),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 8),

                  // Site Pill
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1B1B1B),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: const Color(0xFF2C2C2C)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: const Color(0xFF2BBB89),
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFF2BBB89).withOpacity(0.4),
                                spreadRadius: 2,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Text(
                          'Riverside Site',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFFD6DBE1),
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(Icons.keyboard_arrow_down, size: 14, color: Color(0xFFD6DBE1)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  // Notification bell
                  Stack(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.notifications_none_rounded, color: Color(0xFFD6DBE1), size: 22),
                        onPressed: () => _navigateTo('Alerts'),
                      ),
                      Positioned(
                        right: 12,
                        top: 10,
                        child: Container(
                          width: 8,
                          height: 8,
                          decoration: const BoxDecoration(
                            color: Color(0xFFE54E4E),
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      body: bodyContent,
      bottomNavigationBar: Consumer<AppDataProvider>(
        builder: (context, appData, _) {
          final unhandledAlerts = appData.alerts.where((a) => a['status'] != 'Resolved').length;

          return Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Color(0xFFE9E4D5))),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _buildNavItem(AppTab.dashboard, Icons.grid_view_rounded, 'Home', () => _navigateTo('Dashboard')),
                    _buildNavItem(AppTab.workers, Icons.people_alt_outlined, 'Workers', () => _navigateTo('Workers')),
                    _buildNavItem(AppTab.tracking, Icons.location_on_outlined, 'Track', () => _navigateTo('Live Tracking')),
                    _buildNavItem(
                      AppTab.alerts,
                      Icons.notifications_outlined,
                      'Alerts',
                      () => _navigateTo('Alerts'),
                      badgeCount: unhandledAlerts > 0 ? unhandledAlerts : null,
                    ),
                    _buildNavItem(AppTab.more, Icons.more_horiz_rounded, 'More', _showMoreBottomSheet),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ),
    );
  }

  Widget _buildNavItem(AppTab tab, IconData icon, String label, VoidCallback onTap, {int? badgeCount}) {
    final isSelected = _currentTab == tab;
    final color = isSelected ? const Color(0xFFA77D00) : const Color(0xFF8A95A2);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFFFF4C9).withOpacity(0.5) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(icon, color: isSelected ? const Color(0xFFD5A300) : color, size: 22),
                if (badgeCount != null)
                  Positioned(
                    right: -8,
                    top: -4,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: const BoxDecoration(
                        color: Color(0xFFE54E4E),
                        shape: BoxShape.circle,
                      ),
                      constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                      child: Text(
                        '$badgeCount',
                        style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.bold),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ==========================================
// 1. DASHBOARD VIEW
// ==========================================
class DashboardView extends StatelessWidget {
  final Function(String) onNavigate;
  const DashboardView({super.key, required this.onNavigate});

  @override
  Widget build(BuildContext context) {
    final socketProvider = Provider.of<SocketProvider>(context);
    final firebaseProvider = Provider.of<FirebaseTelemetryProvider>(context);
    final payload = firebaseProvider.latestPayload ?? socketProvider.latestPayload;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Mobile Hero Card
          Consumer<AppDataProvider>(
            builder: (context, appData, _) {
              final activeWorkers = appData.workers.where((w) => w['status'] == 'On site').length;
              final highGasCount = appData.workers.where((w) => (w['gas'] as num? ?? 0) > 100).length;
              final critAlerts = appData.alerts.where((a) => a['severity'] == 'Critical' && a['status'] != 'Resolved').length;

              // Dynamic calculated safety score (100 base, deducted by critical alerts and gas warnings)
              int safetyScore = 100 - (critAlerts * 15) - (highGasCount * 10);
              if (safetyScore < 0) safetyScore = 0;
              if (safetyScore > 100) safetyScore = 100;

              return Column(
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF090909), Color(0xFF171717), Color(0xFF2B250D)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(22),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.35),
                          blurRadius: 18,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Consumer<AuthProvider>(
                            builder: (context, auth, _) {
                              final userName = auth.user?['name'] as String?;
                              final isAuth = auth.isAuthenticated;

                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    isAuth ? 'WELCOME BACK' : 'FACTORY WORKSPACE',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 1.4,
                                      color: const Color(0xFFF5BD00).withOpacity(0.9),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    isAuth && userName != null && userName.isNotEmpty
                                        ? 'Hello,\n$userName'
                                        : 'Worksite\nSafety Hub',
                                    style: const TextStyle(
                                      fontSize: 24,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                      height: 1.15,
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 6),
                              Text(
                                critAlerts > 0
                                    ? '$critAlerts critical alert requires immediate attention.'
                                    : (appData.workers.isEmpty
                                        ? 'Awaiting worker and machine sensor deployment.'
                                        : '$activeWorkers personnel active on site.'),
                                style: const TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFFC7CBD1)),
                              ),
                            ],
                          ),
                        ),
                        // Safety Score Badge
                        Container(
                          width: 86,
                          height: 98,
                          decoration: BoxDecoration(
                            color: const Color(0xFF111111),
                            borderRadius: const BorderRadius.only(
                              topLeft: Radius.circular(38),
                              topRight: Radius.circular(38),
                              bottomLeft: Radius.circular(16),
                              bottomRight: Radius.circular(16),
                            ),
                            border: Border.all(color: const Color(0xFF333333)),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              RichText(
                                text: TextSpan(
                                  children: [
                                    TextSpan(
                                      text: '$safetyScore',
                                      style: TextStyle(
                                        fontFamily: 'Manrope',
                                        fontSize: 26,
                                        fontWeight: FontWeight.bold,
                                        color: safetyScore >= 80 ? const Color(0xFFF5BD00) : const Color(0xFFE54E4E),
                                      ),
                                    ),
                                    const TextSpan(
                                      text: '/100',
                                      style: TextStyle(fontFamily: 'Manrope', fontSize: 11.5, color: Color(0xFFAFAFAF)),
                                    ),
                                  ],
                                ),
                              ),
                              const Text('Safety score', style: TextStyle(fontFamily: 'Manrope', fontSize: 10.5, color: Color(0xFFAFAFAF))),
                              const SizedBox(height: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: safetyScore >= 80 ? const Color(0xFF288366) : const Color(0xFFD84242),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(safetyScore >= 80 ? Icons.check : Icons.warning_rounded, size: 9, color: Colors.white),
                                    const SizedBox(width: 2),
                                    Text(
                                      safetyScore >= 80 ? 'Optimal' : 'Risk',
                                      style: const TextStyle(fontFamily: 'Manrope', fontSize: 9.5, fontWeight: FontWeight.bold, color: Colors.white),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Home Page Quick Login/Sign Up Bar (Prominent action tile)
                  Consumer<AuthProvider>(
                    builder: (context, auth, _) {
                      final isAuth = auth.isAuthenticated;
                      final user = auth.user;

                      return Container(
                        margin: const EdgeInsets.only(top: 14),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFE4E7EC)),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.03),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: isAuth ? const Color(0xFFE5F5EF) : const Color(0xFFFFF4C9),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                isAuth ? Icons.verified_user_rounded : Icons.admin_panel_settings_rounded,
                                color: isAuth ? const Color(0xFF288366) : const Color(0xFFA77D00),
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    isAuth ? 'Signed In: ${user?['name'] ?? 'Admin'}' : 'Admin Access Portal',
                                    style: const TextStyle(
                                      fontFamily: 'Manrope',
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF162536),
                                    ),
                                  ),
                                  Text(
                                    isAuth
                                        ? '${user?['role']} · ${user?['company'] ?? 'Verified'}'
                                        : 'Sign in with Google or create an admin account',
                                    style: const TextStyle(fontFamily: 'Manrope', fontSize: 12.5, color: Color(0xFF7A8794)),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton(
                              onPressed: () {
                                if (isAuth) {
                                  auth.signOut();
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('Successfully logged out.')),
                                  );
                                } else {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(builder: (_) => const AdminAuthScreen()),
                                  );
                                }
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: isAuth ? const Color(0xFFF2F4F7) : const Color(0xFFF5BD00),
                                foregroundColor: const Color(0xFF111111),
                                elevation: 0,
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              child: Text(
                                isAuth ? 'Sign Out' : 'Login / Sign Up',
                                style: const TextStyle(fontFamily: 'Manrope', fontSize: 12.5, fontWeight: FontWeight.bold),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              );
            },
          ),

          // Live Sensor Data Stream section (Firebase Realtime Database / Backend Socket)
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF101D2B),
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(color: Colors.black.withOpacity(0.1), blurRadius: 8, offset: const Offset(0, 3)),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: firebaseProvider.isConnected
                            ? const Color(0xFF38A77D)
                            : (firebaseProvider.isConnecting
                                ? const Color(0xFFF5BD00)
                                : const Color(0xFFE54E4E)),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        firebaseProvider.isConfigured
                            ? (firebaseProvider.isConnected
                                ? 'FIREBASE LIVE TELEMETRY'
                                : (firebaseProvider.isConnecting
                                    ? 'CONNECTING TO FIREBASE...'
                                    : 'FIREBASE DISCONNECTED'))
                            : 'FIREBASE TELEMETRY SETUP',
                        style: TextStyle(
                          fontFamily: 'Manrope',
                          color: firebaseProvider.isConnected
                              ? const Color(0xFF69D0A8)
                              : const Color(0xFFF5BD00),
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.1,
                        ),
                      ),
                    ),
                    if (firebaseProvider.isConfigured)
                      IconButton(
                        tooltip: 'Refresh from Firebase',
                        onPressed: () => firebaseProvider.fetchOnce(),
                        icon: const Icon(Icons.refresh, color: Colors.white70, size: 18),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                      ),
                    TextButton.icon(
                      onPressed: () => _showFirebaseConfigDialog(context, firebaseProvider),
                      icon: const Icon(Icons.settings_outlined, size: 15, color: Color(0xFFF5BD00)),
                      label: Text(
                        firebaseProvider.isConfigured ? 'Config' : 'Connect',
                        style: const TextStyle(color: Color(0xFFF5BD00), fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                  ],
                ),
                if (payload != null) ...[
                  const SizedBox(height: 8),
                  if (payload['safety']?['sos'] == true ||
                      (payload['safety']?['alert'] != null &&
                          payload['safety']?['alert'] != 'None')) ...[
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE54E4E).withOpacity(0.22),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFE54E4E)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.sos_rounded, color: Color(0xFFFF7A7A), size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              payload['safety']?['sos'] == true
                                  ? 'SOS EMERGENCY ALERT: ${payload['safety']?['alert'] ?? 'Help Required'}'
                                  : 'ALERT: ${payload['safety']?['alert']}',
                              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  Row(
                    children: [
                      Text(
                        'Machine 1',
                        style: const TextStyle(color: Colors.white70, fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                      const Spacer(),
                      if (firebaseProvider.lastUpdatedAt != null)
                        Text(
                          'Updated ${TimeOfDay.fromDateTime(firebaseProvider.lastUpdatedAt!).format(context)}',
                          style: const TextStyle(color: Color(0xFF8A95A2), fontSize: 11),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _telemetryItem('OBJ TEMP', '${payload['sensors']?['temperature'] ?? '--'} °C', Icons.thermostat_outlined),
                      _telemetryItem('GAS LEVEL', '${payload['sensors']?['gas_value'] ?? '--'}', Icons.air_outlined),
                      payload['sensors']?['current'] != null
                          ? _telemetryItem('CURRENT', '${payload['sensors']?['current']} A', Icons.bolt_outlined)
                          : _telemetryItem(
                              'AMB TEMP',
                              '${payload['sensors']?['ambient_temperature'] ?? '--'} °C',
                              Icons.device_thermostat_outlined,
                            ),
                    ],
                  ),
                  if (payload['sensors']?['distance_cm'] != null ||
                      payload['sensors']?['heart_rate'] != null ||
                      payload['sensors']?['battery'] != null) ...[
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        if (payload['sensors']?['distance_cm'] != null)
                          _telemetryItem('DISTANCE', '${payload['sensors']?['distance_cm']} cm', Icons.straighten_outlined),
                        if (payload['sensors']?['heart_rate'] != null)
                          _telemetryItem('HEART RATE', '${payload['sensors']?['heart_rate']} bpm', Icons.favorite_outline),
                        if (payload['sensors']?['battery'] != null)
                          _telemetryItem('BATTERY', '${payload['sensors']?['battery']} %', Icons.battery_std_outlined),
                      ],
                    ),
                  ],
                ] else ...[
                  const SizedBox(height: 8),
                  Text(
                    firebaseProvider.lastError != null
                        ? firebaseProvider.lastError!
                        : (firebaseProvider.isConfigured
                            ? 'Waiting for ESP32/Arduino data from Firebase...'
                            : 'Tap Connect and paste your Firebase Realtime Database URL to stream live hardware sensor data.'),
                    style: const TextStyle(color: Colors.white70, fontSize: 12.5, height: 1.35),
                  ),
                ],
              ],
            ),
          ),

          // Separate List of Users and Zones (persists Entered state)
          const SizedBox(height: 16),
          Consumer<AppDataProvider>(
            builder: (context, appData, _) {
              return Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E7EB)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Users & Zones',
                          style: TextStyle(
                            fontFamily: 'Manrope',
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF162536),
                          ),
                        ),
                        Text(
                          '${appData.workers.where((w) => w['status'] == 'On site').length} Entered',
                          style: const TextStyle(
                            fontFamily: 'Manrope',
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF288366),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (appData.workers.isEmpty)
                      const Text(
                        'No users added yet. Add a worker in the Workers tab to manage IN/OUT status.',
                        style: TextStyle(fontSize: 12.5, color: Color(0xFF788591)),
                      )
                    else
                      ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: appData.workers.length,
                        separatorBuilder: (_, __) => const Divider(height: 14, color: Color(0xFFEAECF0)),
                        itemBuilder: (ctx, idx) {
                          final w = appData.workers[idx];
                          final isIn = w['status'] == 'On site';
                          return Row(
                            children: [
                              CircleAvatar(
                                radius: 16,
                                backgroundColor: isIn ? const Color(0xFF288366) : const Color(0xFF9AA4AD),
                                child: Text(
                                  (w['name'] as String? ?? 'W').substring(0, 1).toUpperCase(),
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      w['name'] as String? ?? 'Worker',
                                      style: const TextStyle(
                                        fontFamily: 'Manrope',
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13.5,
                                        color: Color(0xFF162536),
                                      ),
                                    ),
                                    Text(
                                      '${w['loc'] ?? 'Zone 1'} • ${isIn ? 'Entered' : 'Out'}',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: isIn ? const Color(0xFF288366) : const Color(0xFF788591),
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Container(
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF2F4F7),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: const Color(0xFFDCE2E7)),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    GestureDetector(
                                      onTap: () => appData.setWorkerInOut(idx, true),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                                        decoration: BoxDecoration(
                                          color: isIn ? const Color(0xFF288366) : Colors.transparent,
                                          borderRadius: BorderRadius.circular(7),
                                        ),
                                        child: Text(
                                          'IN',
                                          style: TextStyle(
                                            fontFamily: 'Manrope',
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                            color: isIn ? Colors.white : const Color(0xFF667085),
                                          ),
                                        ),
                                      ),
                                    ),
                                    GestureDetector(
                                      onTap: () => appData.setWorkerInOut(idx, false),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                                        decoration: BoxDecoration(
                                          color: !isIn ? const Color(0xFF667085) : Colors.transparent,
                                          borderRadius: BorderRadius.circular(7),
                                        ),
                                        child: Text(
                                          'OUT',
                                          style: TextStyle(
                                            fontFamily: 'Manrope',
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                            color: !isIn ? Colors.white : const Color(0xFF667085),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                  ],
                ),
              );
            },
          ),

          // Site Overview KPI Grid
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Site overview', style: TextStyle(fontFamily: 'Manrope', fontSize: 16, fontWeight: FontWeight.bold, color: const Color(0xFF1F2940))),
                  const Text('Live data · updated now', style: TextStyle(fontFamily: 'Manrope', fontSize: 12.5, color: Color(0xFF979EAB))),
                ],
              ),
              TextButton(
                onPressed: () => onNavigate('Live Tracking'),
                child: const Row(
                  children: [
                    Text('View map', style: TextStyle(fontFamily: 'Manrope', color: Color(0xFFA77D00), fontWeight: FontWeight.bold, fontSize: 13.5)),
                    Icon(Icons.chevron_right, size: 16, color: Color(0xFFA77D00)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Consumer<AppDataProvider>(
            builder: (context, appData, _) {
              return LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth > 550;
                  final activeWorkersCount = appData.workers.where((w) => w['status'] == 'On site').length;
                  final runningMachinesCount = appData.machines.where((m) => m['status'] == 'Running').length;
                  final highGasAlerts = appData.workers.where((w) => (w['gas'] as num? ?? 0) > 100).length;

                  return GridView.count(
                    crossAxisCount: isWide ? 4 : 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    childAspectRatio: isWide ? 2.2 : 1.8,
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => onNavigate('Workers'),
                        child: KpiCard(
                          icon: Icons.people_alt,
                          label: 'On site',
                          value: '${appData.workers.length}',
                          meta: '$activeWorkersCount active now',
                          iconColor: const Color(0xFF9B7400),
                          iconBg: const Color(0xFFFFF4C9),
                        ),
                      ),
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => onNavigate('Machines'),
                        child: KpiCard(
                          icon: Icons.precision_manufacturing,
                          label: 'Machines',
                          value: '${appData.machines.length}',
                          meta: '$runningMachinesCount running',
                          iconColor: const Color(0xFF288366),
                          iconBg: const Color(0xFFE5F5EF),
                        ),
                      ),
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => onNavigate('Zones'),
                        child: KpiCard(
                          icon: Icons.layers,
                          label: 'Active zones',
                          value: '${appData.zones.length}',
                          meta: '${appData.zones.where((z) => z['status'] == 'Active').length} active',
                          iconColor: const Color(0xFF9B7400),
                          iconBg: const Color(0xFFFFF4C9),
                        ),
                      ),
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => onNavigate('Alerts'),
                        child: KpiCard(
                          icon: Icons.warning_amber_rounded,
                          label: 'Open alerts',
                          value: '$highGasAlerts',
                          meta: highGasAlerts > 0 ? '$highGasAlerts gas warning' : 'Normal',
                          iconColor: const Color(0xFFD34C4C),
                          iconBg: const Color(0xFFFDECEC),
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          ),

          // Critical Attention Card (Dynamic)
          Consumer<AppDataProvider>(
            builder: (context, appData, _) {
              final activeAlerts = appData.alerts.where((a) => a['status'] != 'Resolved').toList();
              final criticalAlert = activeAlerts.firstWhere(
                (a) => a['severity'] == 'Critical',
                orElse: () => activeAlerts.isNotEmpty ? activeAlerts.first : <String, dynamic>{},
              );

              if (criticalAlert.isEmpty) {
                return const SizedBox.shrink();
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 22),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: const [
                          Text('Critical attention', style: TextStyle(fontFamily: 'Manrope', fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF1F2940))),
                          Text('Requires immediate action', style: TextStyle(fontFamily: 'Manrope', fontSize: 12.5, color: Color(0xFF979EAB))),
                        ],
                      ),
                      TextButton(
                        onPressed: () => onNavigate('Alerts'),
                        child: const Row(
                          children: [
                            Text('View all', style: TextStyle(fontFamily: 'Manrope', color: Color(0xFFA77D00), fontWeight: FontWeight.bold, fontSize: 13.5)),
                            Icon(Icons.chevron_right, size: 16, color: Color(0xFFA77D00)),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  InkWell(
                    onTap: () => onNavigate('Alerts'),
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFFE8EBEE)),
                        boxShadow: [
                          BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 8, offset: const Offset(0, 2)),
                        ],
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: const BoxDecoration(
                              color: Color(0xFFFFF4C9),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.warning_rounded, color: Color(0xFFA77D00), size: 22),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  criticalAlert['title'] as String? ?? 'Safety Alert',
                                  style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 15.0, color: Color(0xFF172637)),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${criticalAlert['worker']} · ${criticalAlert['location']}',
                                  style: const TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF6F7B8A)),
                                ),
                                const SizedBox(height: 4),
                                Row(
                                  children: [
                                    const Icon(Icons.access_time, size: 11, color: Color(0xFFD84242)),
                                    const SizedBox(width: 4),
                                    Text(criticalAlert['time'] as String? ?? 'Just now', style: const TextStyle(fontFamily: 'Manrope', fontSize: 11.5, color: Color(0xFFD84242), fontWeight: FontWeight.w600)),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const Icon(Icons.chevron_right, color: Color(0xFF9AA4AD)),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),

          // Live Site Map preview
          const SizedBox(height: 22),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFE2E7EB)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: const [
                        Text('Live site map', style: TextStyle(fontFamily: 'Manrope', fontSize: 15.0, fontWeight: FontWeight.bold, color: Color(0xFF233143))),
                        Text('Worker distribution', style: TextStyle(fontFamily: 'Manrope', fontSize: 12.5, color: Color(0xFF8A95A0))),
                      ],
                    ),
                    TextButton(
                      onPressed: () => onNavigate('Live Tracking'),
                      child: const Row(
                        children: [
                          Text('Expand', style: TextStyle(fontFamily: 'Manrope', color: Color(0xFFA77D00), fontSize: 13.5, fontWeight: FontWeight.bold)),
                          Icon(Icons.arrow_forward, size: 14, color: Color(0xFFA77D00)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const SiteMapWidget(isCompact: true),
              ],
            ),
          ),

          // Active alerts list (Dynamic)
          const SizedBox(height: 16),
          Consumer<AppDataProvider>(
            builder: (context, appData, _) {
              final activeAlerts = appData.alerts.where((a) => a['status'] != 'Resolved').take(4).toList();

              return Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E7EB)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: const [
                        Text('Active alerts', style: TextStyle(fontFamily: 'Manrope', fontSize: 15.0, fontWeight: FontWeight.bold, color: Color(0xFF233143))),
                        Text('Realtime safety notifications', style: TextStyle(fontFamily: 'Manrope', fontSize: 12.5, color: Color(0xFF8A95A0))),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (activeAlerts.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Center(
                          child: Text(
                            'No active alerts. All areas operating safely.',
                            style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF788591)),
                          ),
                        ),
                      )
                    else
                      ...activeAlerts.map((a) {
                        final isCrit = a['severity'] == 'Critical';
                        return Column(
                          children: [
                            _alertRow(
                              a['title'] as String? ?? 'Alert',
                              '${a['location']} · ${a['worker']}',
                              a['time'] as String? ?? 'Just now',
                              isCrit ? Colors.red : Colors.amber,
                              isCrit,
                            ),
                            const Divider(height: 18),
                          ],
                        );
                      }),
                    const SizedBox(height: 6),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: () => onNavigate('Alerts'),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: Color(0xFFE5DEAD)),
                          backgroundColor: const Color(0xFFFFFDF5),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                        child: const Text('View all alerts', style: TextStyle(fontFamily: 'Manrope', color: Color(0xFFA77D00), fontSize: 13.5, fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  static void _showFirebaseConfigDialog(
    BuildContext context,
    FirebaseTelemetryProvider firebaseProvider,
  ) {
    final urlCtrl = TextEditingController(text: firebaseProvider.databaseUrl);
    final pathCtrl = TextEditingController(text: firebaseProvider.nodePath);
    final authCtrl = TextEditingController(text: firebaseProvider.authToken);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Firebase Realtime Database', style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Enter your Firebase RTDB URL so the app can fetch live Arduino telemetry pushed from the hardware laptop.',
                style: TextStyle(fontSize: 12.5, color: Color(0xFF5A6572)),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: urlCtrl,
                decoration: const InputDecoration(
                  labelText: 'Database URL',
                  hintText: 'https://your-project-default-rtdb.firebaseio.com',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pathCtrl,
                decoration: const InputDecoration(
                  labelText: 'Node Path (leave blank for root)',
                  hintText: 'Leave blank for Workers/Machine/Safety',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: authCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Database Secret / Auth Token (Optional)',
                  hintText: 'Leave blank if test mode rules are enabled',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              firebaseProvider.configure(
                databaseUrl: urlCtrl.text,
                nodePath: pathCtrl.text,
                authToken: authCtrl.text,
              );
              Navigator.of(ctx).pop();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF101D2B),
              foregroundColor: Colors.white,
            ),
            child: const Text('Save & Connect'),
          ),
        ],
      ),
    );
  }

  static Widget _telemetryItem(String label, String val, IconData icon) {
    return Column(
      children: [
        Icon(icon, color: Colors.white70, size: 18),
        const SizedBox(height: 4),
        Text(val, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15.0)),
        Text(label, style: const TextStyle(color: Color(0xFF8A95A2), fontSize: 10.5)),
      ],
    );
  }

  static Widget _alertRow(String title, String place, String time, Color color, bool actionRequired) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: color.withOpacity(0.12),
            shape: BoxShape.circle,
          ),
          child: Icon(Icons.warning_amber_rounded, color: color, size: 18),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: Color(0xFF2E3C4B))),
              Text('$place · $time', style: const TextStyle(fontSize: 11.5, color: Color(0xFF8A95A0))),
            ],
          ),
        ),
        if (actionRequired)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: const Color(0xFFFDECEC),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text('Action', style: TextStyle(fontFamily: 'Manrope', fontSize: 10.5, fontWeight: FontWeight.bold, color: Color(0xFFC93D3D))),
          ),
      ],
    );
  }
}

class KpiCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final String meta;
  final Color iconColor;
  final Color iconBg;

  const KpiCard({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.meta,
    required this.iconColor,
    required this.iconBg,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E7EB)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: Color(0xFF788591))),
              Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Icon(icon, color: iconColor, size: 15),
              ),
            ],
          ),
          Text(value, style: TextStyle(fontFamily: 'Manrope', fontSize: 20, fontWeight: FontWeight.bold, color: const Color(0xFF172637))),
          Text(meta, style: const TextStyle(fontSize: 11.5, color: Color(0xFF87939E))),
        ],
      ),
    );
  }
}

// ==========================================
// 2. WORKERS VIEW
// ==========================================
class WorkersView extends StatefulWidget {
  const WorkersView({super.key});

  @override
  State<WorkersView> createState() => _WorkersViewState();
}

class _WorkersViewState extends State<WorkersView> {
  String _searchQuery = '';

  void _showWorkerFormDialog({int? editIndex, Map<String, dynamic>? existingWorker}) {
    final isEditing = editIndex != null && existingWorker != null;
    final nameCtrl = TextEditingController(text: isEditing ? existingWorker['name'] : '');
    final roleCtrl = TextEditingController(text: isEditing ? existingWorker['role'] : '');
    final locCtrl = TextEditingController(text: isEditing ? existingWorker['loc'] : '');
    final idCtrl = TextEditingController(text: isEditing ? existingWorker['id'] : 'WG-${1000 + DateTime.now().millisecond}');
    final gasCtrl = TextEditingController(text: isEditing ? '${existingWorker['gas']}' : '45.0');
    final batCtrl = TextEditingController(text: isEditing ? '${existingWorker['bat']}' : '95');
    String status = isEditing ? existingWorker['status'] : 'On site';
    String network = isEditing ? existingWorker['network'] : 'Connected';

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              backgroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF4C9),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.person_add_alt_1_rounded, color: Color(0xFFA77D00), size: 22),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    isEditing ? 'Edit Worker Telemetry' : 'Add New Worker',
                    style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(labelText: 'Worker Name', hintText: 'e.g. John Doe', border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: idCtrl,
                            decoration: const InputDecoration(labelText: 'Worker ID', border: OutlineInputBorder()),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: roleCtrl,
                            decoration: const InputDecoration(labelText: 'Role', hintText: 'e.g. Supervisor', border: OutlineInputBorder()),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: locCtrl,
                      decoration: const InputDecoration(labelText: 'Work Location / Zone', hintText: 'e.g. Zone A · Foundation', border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: gasCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Gas (ppm)', border: OutlineInputBorder()),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: batCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Battery (%)', border: OutlineInputBorder()),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: status,
                            decoration: const InputDecoration(labelText: 'Status', border: OutlineInputBorder()),
                            items: const [
                              DropdownMenuItem(value: 'On site', child: Text('On site')),
                              DropdownMenuItem(value: 'Break', child: Text('Break')),
                              DropdownMenuItem(value: 'Off site', child: Text('Off site')),
                              DropdownMenuItem(value: 'Alert', child: Text('Alert')),
                            ],
                            onChanged: (val) {
                              if (val != null) setDialogState(() => status = val);
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: network,
                            decoration: const InputDecoration(labelText: 'Network', border: OutlineInputBorder()),
                            items: const [
                              DropdownMenuItem(value: 'Connected', child: Text('Connected')),
                              DropdownMenuItem(value: 'Weak signal', child: Text('Weak signal')),
                              DropdownMenuItem(value: 'Offline', child: Text('Offline')),
                            ],
                            onChanged: (val) {
                              if (val != null) setDialogState(() => network = val);
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              actions: [
                if (isEditing)
                  TextButton(
                    onPressed: () {
                      Provider.of<AppDataProvider>(context, listen: false).removeWorker(editIndex);
                      Navigator.pop(ctx);
                    },
                    child: const Text('Delete', style: TextStyle(color: Colors.red)),
                  ),
                OutlinedButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: () {
                    final name = nameCtrl.text.trim();
                    if (name.isEmpty) return;
                    final gasVal = double.tryParse(gasCtrl.text.trim()) ?? 45.0;
                    final batVal = int.tryParse(batCtrl.text.trim()) ?? 95;
                    final appData = Provider.of<AppDataProvider>(context, listen: false);

                    final workerData = {
                      'id': idCtrl.text.trim().isEmpty ? 'WG-${1000 + DateTime.now().millisecond}' : idCtrl.text.trim(),
                      'name': name,
                      'role': roleCtrl.text.trim().isEmpty ? 'Technician' : roleCtrl.text.trim(),
                      'loc': locCtrl.text.trim().isEmpty ? 'General Yard' : locCtrl.text.trim(),
                      'status': status,
                      'color': isEditing ? existingWorker['color'] : const Color(0xFF203756),
                      'bat': batVal,
                      'network': network,
                      'signal': network == 'Connected' ? 92 : (network == 'Weak signal' ? 45 : 0),
                      'gas': gasVal,
                      'gasStatus': gasVal > 100 ? 'Warning' : 'Normal',
                      'sosActive': false,
                      'tone': status == 'Alert' ? 'red' : (status == 'Break' ? 'amber' : (status == 'On site' ? 'green' : 'gray')),
                    };

                    if (isEditing) {
                      appData.updateWorker(editIndex, workerData);
                    } else {
                      appData.addWorker(workerData);
                    }
                    Navigator.pop(ctx);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFF5BD00),
                    foregroundColor: const Color(0xFF111111),
                  ),
                  child: Text(isEditing ? 'Save' : 'Add', style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _triggerEmergencySos(Map<String, dynamic> worker) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
          contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          actionsPadding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: const BoxDecoration(
                  color: Color(0xFFFDE2E2),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.emergency, color: Color(0xFFD84242), size: 28),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'EMERGENCY SOS',
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
                        color: Color(0xFFD84242),
                        letterSpacing: 1.1,
                      ),
                    ),
                    Text(
                      'Worker SOS Alert Triggered',
                      style: TextStyle(fontFamily: 'Manrope', fontSize: 12.5, color: Colors.grey.shade600),
                    ),
                  ],
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF0F0),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFFFD2D2)),
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: worker['color'] as Color? ?? const Color(0xFF203756),
                      radius: 20,
                      child: Text(
                        (worker['name'] as String? ?? 'W').substring(0, (worker['name'] as String? ?? 'W').length >= 2 ? 2 : 1),
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            worker['name'] as String? ?? 'Worker',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Color(0xFF162536)),
                          ),
                          Text(
                            '${worker['role']} · ${worker['id']}',
                            style: TextStyle(fontFamily: 'Manrope', fontSize: 12.5, color: Colors.grey.shade700),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Location: ${worker['loc']}',
                            style: const TextStyle(fontFamily: 'Manrope', fontSize: 12.5, fontWeight: FontWeight.w600, color: Color(0xFFD84242)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'LIVE TELEMETRY SNAPSHOT:',
                style: TextStyle(fontFamily: 'Manrope', fontSize: 11.5, fontWeight: FontWeight.bold, letterSpacing: 1.1, color: Color(0xFF788591)),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _dialogMetric(
                    'Gas Level',
                    '${worker['gas']} ppm',
                    Icons.air_rounded,
                    (worker['gas'] as num? ?? 0) > 100 ? Colors.red : Colors.green,
                  ),
                  _dialogMetric(
                    'Battery Health',
                    '${worker['bat']}%',
                    Icons.battery_std,
                    (worker['bat'] as int? ?? 100) < 20 ? Colors.red : Colors.green,
                  ),
                  _dialogMetric(
                    'Network Signal',
                    '${worker['network']}',
                    Icons.wifi,
                    worker['network'] == 'Connected' ? Colors.green : Colors.red,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF9E6),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFFFE082)),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 18, color: Color(0xFFB78103)),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Dispatch team alerted via siren & dispatch network.',
                        style: TextStyle(fontFamily: 'Manrope', fontSize: 11.5, color: Color(0xFF825D00), fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            OutlinedButton(
              onPressed: () {
                Navigator.pop(dialogContext);
              },
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Color(0xFFD9DFE5)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              child: const Text('Dismiss', style: TextStyle(fontFamily: 'Manrope', color: Color(0xFF596676))),
            ),
            ElevatedButton.icon(
              onPressed: () {
                Navigator.pop(dialogContext);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Medical & Security team dispatched to ${worker['name']} (${worker['loc']})'),
                    backgroundColor: const Color(0xFF080808),
                  ),
                );
              },
              icon: const Icon(Icons.send_rounded, size: 16),
              label: const Text('Dispatch Rescue', style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFD84242),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _dialogMetric(String label, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F7F5),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(height: 4),
          Text(value, style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 13.5, color: color)),
          Text(label, style: const TextStyle(fontFamily: 'Manrope', fontSize: 10.5, color: Color(0xFF788591))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final appData = Provider.of<AppDataProvider>(context);
    final socketProvider = Provider.of<SocketProvider>(context);
    final firebaseProvider = Provider.of<FirebaseTelemetryProvider>(context);
    final payload = firebaseProvider.latestPayload ?? socketProvider.latestPayload;

    // Apply real-time payload safely after build if worker ID matches
    if (payload != null && payload['worker_id'] != null) {
      final wId = payload['worker_id'].toString();
      final sensors = payload['sensors'] as Map<String, dynamic>?;
      final rfid = payload['rfid'] as Map<String, dynamic>?;
      if (sensors != null) {
        final newGas = sensors['gas_value'] != null ? (sensors['gas_value'] as num).toDouble() : null;
        final newBat = sensors['battery'] != null ? (sensors['battery'] as num).toInt() : null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          appData.updateWorkerTelemetry(wId, gas: newGas, battery: newBat);
        });
      }
      if (rfid != null && rfid['present'] == true) {
        final wName = (rfid['name'] ?? 'Zayan').toString();
        final wZone = (rfid['zone'] ?? 'Zone 1').toString();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          appData.ensureEnteredWorker(name: wName, zone: wZone);
        });
      }
    }

    final filteredWorkers = appData.workers.where((w) {
      final q = _searchQuery.toLowerCase();
      final name = (w['name'] as String? ?? '').toLowerCase();
      final role = (w['role'] as String? ?? '').toLowerCase();
      final loc = (w['loc'] as String? ?? '').toLowerCase();
      return name.contains(q) || role.contains(q) || loc.contains(q);
    }).toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Workers', style: TextStyle(fontFamily: 'Manrope', fontSize: 22, fontWeight: FontWeight.bold, color: Color(0xFF162536))),
                  const Text('Manage workforce & realtime telemetry sensors', style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF7A8794))),
                ],
              ),
              ElevatedButton.icon(
                onPressed: () => _showWorkerFormDialog(),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Add worker', style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFF5BD00),
                  foregroundColor: const Color(0xFF111111),
                  elevation: 1,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Search Bar
          TextField(
            onChanged: (val) => setState(() => _searchQuery = val),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search, size: 20, color: Color(0xFF85909B)),
              hintText: 'Search workers by name, role, or zone...',
              hintStyle: const TextStyle(fontSize: 14.5),
              filled: true,
              fillColor: Colors.white,
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFDCE2E7)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFDCE2E7)),
              ),
            ),
          ),
          const SizedBox(height: 16),
          // Live RFID Reader Status (Workers section only)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF101D2B),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: payload?['rfid']?['present'] == true
                    ? const Color(0xFF38A77D)
                    : const Color(0xFF334155),
                width: 1.2,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.nfc_rounded,
                      color: payload?['rfid']?['present'] == true
                          ? const Color(0xFF69D0A8)
                          : const Color(0xFF94A3B8),
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      'RFID READER STATUS',
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.0,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Refresh RFID status',
                      onPressed: () => firebaseProvider.fetchOnce(),
                      icon: const Icon(Icons.refresh, color: Colors.white70, size: 17),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                      decoration: BoxDecoration(
                        color: payload?['rfid']?['present'] == true
                            ? const Color(0xFF38A77D).withOpacity(0.22)
                            : Colors.white.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        payload?['rfid']?['present'] == true
                            ? 'Yes • ${payload?['rfid']?['zone'] ?? 'Zone 1'} Entered'
                            : 'No',
                        style: TextStyle(
                          color: payload?['rfid']?['present'] == true
                              ? const Color(0xFF69D0A8)
                              : Colors.white70,
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (payload?['rfid']?['present'] == true)
                  Text(
                    '${payload?['rfid']?['name']} entered ${payload?['rfid']?['zone'] ?? 'Zone 1'}  •  UID: ${payload?['rfid']?['uid']}  •  Access: ${payload?['rfid']?['access']}',
                    style: const TextStyle(color: Colors.white70, fontSize: 12.5),
                  )
                else
                  const Text(
                    'No RFID tag detected near the reader.',
                    style: TextStyle(color: Color(0xFF9EB0C2), fontSize: 12.5),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // Worker Sensor Cards or Empty State
          if (filteredWorkers.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFE2E7EB)),
              ),
              child: Column(
                children: [
                  const Icon(Icons.group_off_outlined, size: 48, color: Color(0xFF9AA4AD)),
                  const SizedBox(height: 12),
                  const Text(
                    'No workers found',
                    style: TextStyle(fontFamily: 'Manrope', fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF2B3949)),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Tap "Add worker" above to enter worker telemetry records.',
                    style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF788591)),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: () => _showWorkerFormDialog(),
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('Add First Worker', style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFF5BD00),
                      foregroundColor: const Color(0xFF111111),
                    ),
                  ),
                ],
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: filteredWorkers.length,
              separatorBuilder: (_, __) => const SizedBox(height: 14),
              itemBuilder: (context, index) {
                final w = filteredWorkers[index];
                final realIndex = appData.workers.indexOf(w);
                final isHighGas = (w['gas'] as num? ?? 0) > 100;
                final isLowBat = (w['bat'] as int? ?? 100) < 20;
                final isOnline = (w['network'] as String? ?? '') == 'Connected';

                return Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: isHighGas ? const Color(0xFFFFC5C5) : const Color(0xFFE2E7EB),
                      width: isHighGas ? 1.5 : 1.0,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: isHighGas ? const Color(0xFFD84242).withOpacity(0.08) : Colors.black.withOpacity(0.03),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      // Header Row: Avatar, Name, Role, Status & SOS Button
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: [
                            Stack(
                              children: [
                                CircleAvatar(
                                  backgroundColor: w['color'] as Color? ?? const Color(0xFF203756),
                                  radius: 22,
                                  child: Text(
                                    (w['name'] as String? ?? 'W').split(' ').map((x) => x.isNotEmpty ? x[0] : '').join().substring(0, (w['name'] as String? ?? 'W').split(' ').map((x) => x.isNotEmpty ? x[0] : '').join().length >= 2 ? 2 : 1),
                                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14.5),
                                  ),
                                ),
                                Positioned(
                                  right: 0,
                                  bottom: 0,
                                  child: Container(
                                    width: 10,
                                    height: 10,
                                    decoration: BoxDecoration(
                                      color: isOnline ? const Color(0xFF288366) : const Color(0xFFD84242),
                                      shape: BoxShape.circle,
                                      border: Border.all(color: Colors.white, width: 2),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        w['name'] as String? ?? 'Worker',
                                        style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 15.0, color: Color(0xFF2B3949)),
                                      ),
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFF2F4F7),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          w['id'] as String? ?? '',
                                          style: const TextStyle(fontFamily: 'Manrope', fontSize: 10.5, fontWeight: FontWeight.w600, color: Color(0xFF667085)),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text('${w['role']} · ${w['loc']}', style: const TextStyle(fontFamily: 'Manrope', fontSize: 12.5, color: Color(0xFF788591))),
                                ],
                              ),
                            ),
                            // Manual In / Out toggle per worker
                            Container(
                              decoration: BoxDecoration(
                                color: const Color(0xFFF2F4F7),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: const Color(0xFFDCE2E7)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  GestureDetector(
                                    onTap: () => appData.setWorkerInOut(realIndex, true),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                      decoration: BoxDecoration(
                                        color: w['status'] == 'On site' ? const Color(0xFF288366) : Colors.transparent,
                                        borderRadius: BorderRadius.circular(7),
                                      ),
                                      child: Text(
                                        'IN',
                                        style: TextStyle(
                                          fontFamily: 'Manrope',
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: w['status'] == 'On site' ? Colors.white : const Color(0xFF667085),
                                        ),
                                      ),
                                    ),
                                  ),
                                  GestureDetector(
                                    onTap: () => appData.setWorkerInOut(realIndex, false),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                      decoration: BoxDecoration(
                                        color: w['status'] != 'On site' ? const Color(0xFF667085) : Colors.transparent,
                                        borderRadius: BorderRadius.circular(7),
                                      ),
                                      child: Text(
                                        'OUT',
                                        style: TextStyle(
                                          fontFamily: 'Manrope',
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: w['status'] != 'On site' ? Colors.white : const Color(0xFF667085),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            // Edit/Update button
                            IconButton(
                              icon: const Icon(Icons.edit_outlined, size: 18, color: Color(0xFF8A95A0)),
                              onPressed: () => _showWorkerFormDialog(editIndex: realIndex, existingWorker: w),
                              tooltip: 'Edit worker details',
                            ),
                            // SOS Trigger Button
                            InkWell(
                              onTap: () => _triggerEmergencySos(w),
                              borderRadius: BorderRadius.circular(10),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  gradient: const LinearGradient(
                                    colors: [Color(0xFFE44A4A), Color(0xFFB52323)],
                                  ),
                                  borderRadius: BorderRadius.circular(10),
                                  boxShadow: [
                                    BoxShadow(
                                      color: const Color(0xFFD84242).withOpacity(0.35),
                                      blurRadius: 6,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.warning_rounded, color: Colors.white, size: 14),
                                    SizedBox(width: 4),
                                    Text(
                                      'SOS',
                                      style: TextStyle(
                                        fontFamily: 'Manrope',
                                        fontWeight: FontWeight.w900,
                                        fontSize: 12.5,
                                        color: Colors.white,
                                        letterSpacing: 0.8,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      // Sensor & Device Telemetry Bar (Gas Sensor & Device Health)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: const BoxDecoration(
                          color: Color(0xFFF9FAFB),
                          borderRadius: BorderRadius.vertical(bottom: Radius.circular(15)),
                          border: Border(top: BorderSide(color: Color(0xFFEAECF0))),
                        ),
                        child: Row(
                          children: [
                            // 1. Gas Sensor Value
                            Expanded(
                              child: _telemetryBadge(
                                title: 'Gas Sensor Value',
                                value: '${w['gas']} ppm',
                                icon: Icons.air_rounded,
                                isWarning: isHighGas,
                                statusText: isHighGas ? 'Warning: High' : 'Normal / Safe',
                                color: isHighGas ? const Color(0xFFD84242) : const Color(0xFF288366),
                              ),
                            ),
                            Container(width: 1, height: 34, color: const Color(0xFFEAECF0)),

                            // 2. Device Health (Battery Health % + Network Connectivity)
                            Expanded(
                              child: _deviceHealthBadge(
                                battery: w['bat'] as int? ?? 100,
                                network: w['network'] as String? ?? 'Connected',
                                signal: w['signal'] as int? ?? 90,
                                isLowBat: isLowBat,
                                isOnline: isOnline,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _telemetryBadge({
    required String title,
    required String value,
    required IconData icon,
    required bool isWarning,
    required String statusText,
    required Color color,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 12, color: color),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontFamily: 'Manrope', fontSize: 10.5, color: Color(0xFF667085), fontWeight: FontWeight.w500),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(fontFamily: 'Manrope', fontSize: 12.5, fontWeight: FontWeight.bold, color: color),
          ),
          Text(
            statusText,
            style: TextStyle(fontFamily: 'Manrope', fontSize: 9.5, fontWeight: FontWeight.w600, color: color.withOpacity(0.85)),
          ),
        ],
      ),
    );
  }

  Widget _deviceHealthBadge({
    required int battery,
    required String network,
    required int signal,
    required bool isLowBat,
    required bool isOnline,
  }) {
    final batColor = isLowBat ? const Color(0xFFD84242) : (battery < 40 ? const Color(0xFFE48D1D) : const Color(0xFF288366));
    final netColor = isOnline ? const Color(0xFF288366) : const Color(0xFFD84242);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.health_and_safety_outlined, size: 12, color: batColor),
              const SizedBox(width: 4),
              const Expanded(
                child: Text(
                  'Device Health',
                  style: TextStyle(fontFamily: 'Manrope', fontSize: 10.5, color: Color(0xFF667085), fontWeight: FontWeight.w500),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              Icon(
                battery > 80 ? Icons.battery_full_rounded : (battery > 30 ? Icons.battery_5_bar_rounded : Icons.battery_alert_rounded),
                size: 13,
                color: batColor,
              ),
              const SizedBox(width: 3),
              Text(
                '$battery%',
                style: TextStyle(fontFamily: 'Manrope', fontSize: 12.5, fontWeight: FontWeight.bold, color: batColor),
              ),
            ],
          ),
          Row(
            children: [
              Icon(isOnline ? Icons.wifi : Icons.wifi_off, size: 9, color: netColor),
              const SizedBox(width: 3),
              Expanded(
                child: Text(
                  network,
                  style: TextStyle(fontFamily: 'Manrope', fontSize: 9.5, fontWeight: FontWeight.w600, color: netColor),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ==========================================
// 3. LIVE TRACKING VIEW (With Real-Time OpenStreetMap & Device Geolocation)
// ==========================================
class LiveTrackingView extends StatefulWidget {
  const LiveTrackingView({super.key});

  @override
  State<LiveTrackingView> createState() => _LiveTrackingViewState();
}

class _LiveTrackingViewState extends State<LiveTrackingView> {
  static const MethodChannel _buzzerChannel = MethodChannel('com.example.factory_safe_app/buzzer');

  String selectedWorker = 'Marcus Chen';
  bool _showOsm = true; // Toggle between OpenStreetMap and Site Blueprint layout
  final MapController _mapController = MapController();
  final TransformationController _siteTransformCtrl = TransformationController();

  // Location variables
  LatLng? _currentPosition;
  String _locationAddress = 'Detecting device location...';
  String _networkCity = '';
  bool _isLoadingLocation = true;
  String? _locationError;
  StreamSubscription<Position>? _positionStream;

  // Custom Hazard Zone drawing & geofence alert state
  bool _isDrawingZone = false;
  final List<LatLng> _draftPolygonPoints = [];
  bool _isInHazardZone = false;
  String? _activeHazardZoneName;
  String? _lastAlertedZoneId;
  bool _isBuzzerActive = false;
  bool _buzzerMuted = false;

  @override
  void initState() {
    super.initState();
    _initFastLocationTracking();
  }

  Future<void> _initFastLocationTracking() async {
    await _ensureLocationPermission();
    _startLiveLocationStream();
    _fetchLocation();
  }

  Future<bool> _ensureLocationPermission() async {
    final isLinuxDesktop = !kIsWeb && Platform.isLinux;
    if (isLinuxDesktop) return false;
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return false;
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      return permission == LocationPermission.whileInUse ||
          permission == LocationPermission.always;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _positionStream?.cancel();
    _siteTransformCtrl.dispose();
    _stopBuzzer();
    super.dispose();
  }

  Future<void> _startBuzzer() async {
    if (_isBuzzerActive || _buzzerMuted) return;
    _isBuzzerActive = true;
    try {
      await _buzzerChannel.invokeMethod('startBuzzer');
    } catch (_) {
      // Fallback for non-Android platforms
      SystemSound.play(SystemSoundType.alert);
      HapticFeedback.heavyImpact();
    }
  }

  Future<void> _stopBuzzer() async {
    if (!_isBuzzerActive) return;
    _isBuzzerActive = false;
    try {
      await _buzzerChannel.invokeMethod('stopBuzzer');
    } catch (_) {}
  }

  /// Ray-casting point-in-polygon check
  bool _isPointInPolygon(LatLng point, List<LatLng> polygon) {
    if (polygon.length < 3) return false;
    bool inside = false;
    for (int i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
      final xi = polygon[i].latitude;
      final yi = polygon[i].longitude;
      final xj = polygon[j].latitude;
      final yj = polygon[j].longitude;

      final intersect = ((yi > point.longitude) != (yj > point.longitude)) &&
          (point.latitude < (xj - xi) * (point.longitude - yi) / ((yj - yi) == 0 ? 1e-12 : (yj - yi)) + xi);
      if (intersect) inside = !inside;
    }
    return inside;
  }

  void _checkHazardGeofence() {
    if (!mounted || _currentPosition == null) return;
    final appData = Provider.of<AppDataProvider>(context, listen: false);
    final pos = _currentPosition!;

    Map<String, dynamic>? matchedZone;
    for (final zone in appData.customHazardZones) {
      final pts = zone['points'] as List<LatLng>;
      if (_isPointInPolygon(pos, pts)) {
        matchedZone = zone;
        break;
      }
    }

    if (matchedZone != null) {
      final zoneId = matchedZone['id'] as String;
      final zoneName = matchedZone['name'] as String;
      final isNewEntry = !_isInHazardZone || _lastAlertedZoneId != zoneId;

      setState(() {
        _isInHazardZone = true;
        _activeHazardZoneName = zoneName;
      });

      if (isNewEntry) {
        _lastAlertedZoneId = zoneId;
        _buzzerMuted = false;
        appData.addAlert({
          'title': 'Hazard Zone Breach: $zoneName',
          'zone': zoneName,
          'time': 'Just now',
          'severity': 'Critical',
          'status': 'Active',
          'tone': 'red',
        });
      }

      if (!_buzzerMuted) {
        _startBuzzer();
      }
    } else {
      if (_isInHazardZone || _isBuzzerActive) {
        setState(() {
          _isInHazardZone = false;
          _activeHazardZoneName = null;
          _lastAlertedZoneId = null;
          _buzzerMuted = false;
        });
        _stopBuzzer();
      }
    }
  }

  void _startLiveLocationStream() {
    final isLinuxDesktop = !kIsWeb && Platform.isLinux;
    if (isLinuxDesktop) return;
    _positionStream?.cancel();

    try {
      final LocationSettings locationSettings = (!kIsWeb && Platform.isAndroid)
          ? AndroidSettings(
              accuracy: LocationAccuracy.bestForNavigation,
              distanceFilter: 0,
              intervalDuration: const Duration(milliseconds: 500),
            )
          : const LocationSettings(
              accuracy: LocationAccuracy.bestForNavigation,
              distanceFilter: 0,
            );

      _positionStream = Geolocator.getPositionStream(locationSettings: locationSettings).listen(
        (Position pos) {
          if (!mounted) return;
          if (Provider.of<FirebaseTelemetryProvider>(context, listen: false).remoteLocation != null) {
            return;
          }
          final hadPosition = _currentPosition != null;
          final newPos = LatLng(pos.latitude, pos.longitude);
          setState(() {
            _currentPosition = newPos;
            _isLoadingLocation = false;
            if (_locationAddress == 'Detecting device location...' ||
                _locationAddress.startsWith('Lat:')) {
              _locationAddress = 'Lat: ${pos.latitude.toStringAsFixed(5)}, Lon: ${pos.longitude.toStringAsFixed(5)}';
            }
          });
          if (!hadPosition) {
            _mapController.move(newPos, 17.0);
          }
          _checkHazardGeofence();
        },
        onError: (e) {
          debugPrint('Position stream error: $e');
        },
      );
    } catch (e) {
      debugPrint('Unable to start position stream: $e');
    }
  }

  LatLng _polygonCentroid(List<LatLng> points) {
    double latSum = 0;
    double lonSum = 0;
    for (final p in points) {
      latSum += p.latitude;
      lonSum += p.longitude;
    }
    return LatLng(latSum / points.length, lonSum / points.length);
  }

  void _showSaveZoneDialog() {
    if (_draftPolygonPoints.length < 4) return;
    final appData = Provider.of<AppDataProvider>(context, listen: false);
    final nameCtrl = TextEditingController(text: 'Hazard Zone ${appData.customHazardZones.length + 1}');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Color(0xFFE54E4E)),
            SizedBox(width: 8),
            Text('Save Hazardous Zone', style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 17)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Entering this 4-point square hazard zone will trigger a device buzzer alert.',
              style: TextStyle(fontFamily: 'Manrope', fontSize: 13, color: Color(0xFF475467)),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: nameCtrl,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Zone Name',
                hintText: 'e.g. High Voltage Perimeter',
                filled: true,
                fillColor: const Color(0xFFF9FAFB),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: Color(0xFF667085))),
          ),
          ElevatedButton(
            onPressed: () {
              appData.addCustomHazardZone(nameCtrl.text, _draftPolygonPoints);
              Navigator.pop(ctx);
              setState(() {
                _isDrawingZone = false;
                _draftPolygonPoints.clear();
              });
              _checkHazardGeofence();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Hazardous zone "${nameCtrl.text.trim()}" saved.'),
                  backgroundColor: const Color(0xFF288366),
                ),
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE54E4E),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Save Zone', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  void _showZoneOptionsDialog(Map<String, dynamic> zone) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.dangerous_outlined, color: Color(0xFFE54E4E)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                zone['name'] as String,
                style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 16),
              ),
            ),
          ],
        ),
        content: Text(
          'Custom hazardous geofence with ${(zone['points'] as List<LatLng>).length} boundary points.',
          style: const TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF475467)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Provider.of<AppDataProvider>(context, listen: false).removeCustomHazardZone(zone['id'] as String);
              Navigator.pop(ctx);
              _checkHazardGeofence();
            },
            icon: const Icon(Icons.delete_outline, size: 18),
            label: const Text('Delete Zone'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE54E4E),
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  void _showManageZonesSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return Consumer<AppDataProvider>(
          builder: (context, appData, _) {
            final zones = appData.customHazardZones;
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Drawn Hazardous Zones',
                          style: TextStyle(fontFamily: 'Manrope', fontSize: 17, fontWeight: FontWeight.bold, color: Color(0xFF162536)),
                        ),
                        if (zones.isNotEmpty)
                          TextButton.icon(
                            onPressed: () {
                              appData.clearCustomHazardZones();
                              Navigator.pop(ctx);
                              _checkHazardGeofence();
                            },
                            icon: const Icon(Icons.delete_sweep_outlined, size: 18, color: Color(0xFFE54E4E)),
                            label: const Text('Delete All', style: TextStyle(color: Color(0xFFE54E4E), fontWeight: FontWeight.bold)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (zones.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Center(
                          child: Text(
                            'No custom hazardous zones drawn.',
                            style: TextStyle(fontFamily: 'Manrope', color: Color(0xFF667085), fontSize: 13.5),
                          ),
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 260),
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: zones.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, index) {
                            final zone = zones[index];
                            final name = zone['name'] as String;
                            final pts = zone['points'] as List<LatLng>;
                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFECEB),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(Icons.warning_amber_rounded, color: Color(0xFFE54E4E), size: 20),
                              ),
                              title: Text(name, style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 14)),
                              subtitle: Text('${pts.length}-point perimeter', style: const TextStyle(fontFamily: 'Manrope', fontSize: 12, color: Color(0xFF667085))),
                              trailing: IconButton(
                                tooltip: 'Delete Zone',
                                icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFFE54E4E)),
                                onPressed: () {
                                  appData.removeCustomHazardZone(zone['id'] as String);
                                  _checkHazardGeofence();
                                  if (appData.customHazardZones.isEmpty && Navigator.canPop(ctx)) {
                                    Navigator.pop(ctx);
                                  }
                                },
                              ),
                              onTap: () {
                                Navigator.pop(ctx);
                                _mapController.move(_polygonCentroid(pts), 17.0);
                              },
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _fetchLocation() async {
    if (_currentPosition == null) {
      setState(() {
        _isLoadingLocation = true;
        _locationError = null;
      });
    }

    double? lat;
    double? lon;
    String address = '';

    // Step 1: Try instant last-known + live GPS via geolocator
    final isLinuxDesktop = !kIsWeb && Platform.isLinux;
    if (!isLinuxDesktop) {
      try {
        final hasPerm = await _ensureLocationPermission();
        if (hasPerm) {
          // Instant cached fix so UI & map appear immediately
          final lastKnown = await Geolocator.getLastKnownPosition();
          if (lastKnown != null && mounted && _currentPosition == null) {
            final quickPos = LatLng(lastKnown.latitude, lastKnown.longitude);
            setState(() {
              _currentPosition = quickPos;
              _locationAddress = 'Lat: ${lastKnown.latitude.toStringAsFixed(5)}, Lon: ${lastKnown.longitude.toStringAsFixed(5)}';
              _isLoadingLocation = false;
            });
            _mapController.move(quickPos, 17.0);
            _checkHazardGeofence();
          }

          final position = await Geolocator.getCurrentPosition(
            desiredAccuracy: LocationAccuracy.bestForNavigation,
            timeLimit: const Duration(seconds: 3),
          );
          lat = position.latitude;
          lon = position.longitude;
        }
      } catch (e) {
        // Silently fall back if GPS method channel is not available
      }
    }

    // Step 2: Fallback to IP geolocation (works on Laptop / Linux desktop / WiFi)
    if (lat == null || lon == null) {
      try {
        final res = await http.get(Uri.parse('http://ip-api.com/json')).timeout(const Duration(seconds: 4));
        if (res.statusCode == 200) {
          final data = json.decode(res.body);
          if (data['status'] == 'success') {
            lat = (data['lat'] as num).toDouble();
            lon = (data['lon'] as num).toDouble();
            _networkCity = '${data['city'] ?? ''}, ${data['regionName'] ?? ''}, ${data['country'] ?? ''}';
            address = _networkCity;
          }
        }
      } catch (e) {
        debugPrint('IP Geolocation fallback failed: $e');
      }
    }

    // Default fallback to Riverside site coordinate if offline or unreachable
    lat ??= _currentPosition?.latitude ?? 11.0102;
    lon ??= _currentPosition?.longitude ?? 76.9701;

    if (mounted) {
      final pos = LatLng(lat, lon);
      setState(() {
        _currentPosition = pos;
        if (address.isNotEmpty) {
          _locationAddress = address;
        } else if (_locationAddress == 'Detecting device location...') {
          _locationAddress = 'Lat: ${lat!.toStringAsFixed(5)}, Lon: ${lon!.toStringAsFixed(5)}';
        }
        _isLoadingLocation = false;
      });
      _mapController.move(pos, 17.0);
      _checkHazardGeofence();
    }

    // Step 3: Reverse geocode in background without blocking map or stream
    try {
      final geoUrl = Uri.parse('https://nominatim.openstreetmap.org/reverse?format=json&lat=$lat&lon=$lon');
      final geoRes = await http.get(geoUrl, headers: {'User-Agent': 'FactorySafeApp/1.0'}).timeout(const Duration(seconds: 5));
      if (geoRes.statusCode == 200 && mounted) {
        final geoData = json.decode(geoRes.body);
        final displayName = geoData['display_name'];
        if (displayName != null && displayName.toString().isNotEmpty) {
          setState(() {
            _locationAddress = displayName.toString();
          });
        }
      }
    } catch (e) {
      debugPrint('Reverse geocoding failed: $e');
    }
  }

  void _recenter() {
    if (_showOsm) {
      if (_currentPosition != null) {
        _mapController.move(_currentPosition!, 16.5);
      }
    } else {
      _siteTransformCtrl.value = Matrix4.identity();
    }
  }

  void _zoomSite(double factor) {
    final currentScale = _siteTransformCtrl.value.getMaxScaleOnAxis();
    final targetScale = (currentScale * factor).clamp(0.5, 5.0);
    final ratio = targetScale / currentScale;
    final currentMatrix = _siteTransformCtrl.value.clone();
    currentMatrix.scale(ratio);
    _siteTransformCtrl.value = currentMatrix;
  }

  @override
  Widget build(BuildContext context) {
    final firebaseProvider = Provider.of<FirebaseTelemetryProvider>(context);
    final remoteLoc = firebaseProvider.remoteLocation;
    if (remoteLoc != null) {
      final remotePos = LatLng(
        (remoteLoc['lat'] as num).toDouble(),
        (remoteLoc['lon'] as num).toDouble(),
      );
      if (_currentPosition == null ||
          (_currentPosition!.latitude - remotePos.latitude).abs() > 1e-6 ||
          (_currentPosition!.longitude - remotePos.longitude).abs() > 1e-6) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          setState(() {
            _currentPosition = remotePos;
            _isLoadingLocation = false;
            _locationAddress = 'Remote Mobile: ${remotePos.latitude.toStringAsFixed(5)}, ${remotePos.longitude.toStringAsFixed(5)}';
          });
          if (_showOsm) {
            _mapController.move(remotePos, 16.5);
          }
          _checkHazardGeofence();
        });
      }
    }

    final currentPos = _currentPosition ?? const LatLng(11.0102, 76.9701);
    final appData = Provider.of<AppDataProvider>(context);

    // Dynamic workers positioned around user / site coordinates
    final workerMarkers = appData.workers.asMap().entries.map((entry) {
      final i = entry.key;
      final w = entry.value;
      final latOffset = ((i % 4) - 1.5) * 0.0009;
      final lonOffset = (((i ~/ 4) % 4) - 1.5) * 0.0011;
      return {
        'name': w['name'] as String? ?? 'Worker',
        'role': w['role'] as String? ?? 'Personnel',
        'loc': w['loc'] as String? ?? 'Site',
        'lat': (w['lat'] as num?)?.toDouble() ?? (currentPos.latitude + latOffset),
        'lon': (w['lon'] as num?)?.toDouble() ?? (currentPos.longitude + lonOffset),
        'color': w['color'] as Color? ?? const Color(0xFF203756),
      };
    }).toList();

    return Column(
      children: [
        // Header with Map Mode Toggle
        Container(
          color: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Live tracking', style: TextStyle(fontFamily: 'Manrope', fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF162536))),
              // View switcher pill
              Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F4F7),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFE4E7EC)),
                ),
                padding: const EdgeInsets.all(3),
                child: Row(
                  children: [
                    InkWell(
                      onTap: () => setState(() => _showOsm = true),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: _showOsm ? const Color(0xFFF5BD00) : Colors.transparent,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.map, size: 13, color: _showOsm ? const Color(0xFF111111) : const Color(0xFF667085)),
                            const SizedBox(width: 4),
                            Text('OSM', style: TextStyle(fontFamily: 'Manrope', fontSize: 12.5, fontWeight: FontWeight.bold, color: _showOsm ? const Color(0xFF111111) : const Color(0xFF667085))),
                          ],
                        ),
                      ),
                    ),
                    InkWell(
                      onTap: () => setState(() => _showOsm = false),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: !_showOsm ? const Color(0xFF080808) : Colors.transparent,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.dashboard_customize_outlined, size: 13, color: !_showOsm ? const Color(0xFFF5BD00) : const Color(0xFF667085)),
                            const SizedBox(width: 4),
                            Text('Site', style: TextStyle(fontFamily: 'Manrope', fontSize: 12.5, fontWeight: FontWeight.bold, color: !_showOsm ? Colors.white : const Color(0xFF667085))),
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

        // Map Area
        Expanded(
          child: Stack(
            children: [
              if (_showOsm)
                // Realtime OpenStreetMap Layer with Custom Drawn Hazardous Zones
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: currentPos,
                    initialZoom: 16.5,
                    minZoom: 4,
                    maxZoom: 19,
                    onTap: (tapPosition, point) {
                      if (_isDrawingZone && _draftPolygonPoints.length < 4) {
                        setState(() {
                          _draftPolygonPoints.add(point);
                        });
                      }
                    },
                  ),
                  children: [
                    // OpenStreetMap Standard Tiles
                    TileLayer(
                      urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.example.factory_safe_app',
                      maxZoom: 19,
                    ),

                    // Saved Custom Hazardous Zones + Draft 4-Point Square Preview
                    if (appData.customHazardZones.isNotEmpty || (_isDrawingZone && _draftPolygonPoints.length == 4))
                      PolygonLayer(
                        polygons: [
                          ...appData.customHazardZones.map((zone) {
                            final pts = zone['points'] as List<LatLng>;
                            return Polygon(
                              points: pts,
                              color: const Color(0xFFE54E4E).withOpacity(0.28),
                              borderColor: const Color(0xFFE54E4E),
                              borderStrokeWidth: 2.5,
                            );
                          }),
                          if (_isDrawingZone && _draftPolygonPoints.length == 4)
                            Polygon(
                              points: _draftPolygonPoints,
                              color: const Color(0xFFF5BD00).withOpacity(0.28),
                              borderColor: const Color(0xFFE54E4E),
                              borderStrokeWidth: 2.5,
                            ),
                        ],
                      ),

                    // Draft Polyline while drawing (closes the 4-point square when 4 corners are placed)
                    if (_isDrawingZone && _draftPolygonPoints.length >= 2)
                      PolylineLayer(
                        polylines: [
                          Polyline(
                            points: _draftPolygonPoints.length == 4
                                ? [..._draftPolygonPoints, _draftPolygonPoints.first]
                                : _draftPolygonPoints,
                            color: const Color(0xFFE54E4E),
                            strokeWidth: 3.0,
                          ),
                        ],
                      ),

                    // Markers Layer (Device location + Workers + Zone labels + Draft vertices)
                    MarkerLayer(
                      markers: [
                        // Custom Hazard Zone Labels (tappable to inspect/delete)
                        ...appData.customHazardZones.map((zone) {
                          final pts = zone['points'] as List<LatLng>;
                          final center = _polygonCentroid(pts);
                          final name = zone['name'] as String;
                          return Marker(
                            point: center,
                            width: 150,
                            height: 32,
                            child: GestureDetector(
                              onTap: () => _showZoneOptionsDialog(zone),
                              child: Center(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFE54E4E).withOpacity(0.92),
                                    borderRadius: BorderRadius.circular(8),
                                    boxShadow: [
                                      BoxShadow(color: Colors.black.withOpacity(0.25), blurRadius: 4),
                                    ],
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 13),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontFamily: 'Manrope',
                                            color: Colors.white,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      const Icon(Icons.delete_outline, color: Colors.white, size: 13),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        }),

                        // Draft Polygon Vertex Markers
                        if (_isDrawingZone)
                          ..._draftPolygonPoints.asMap().entries.map((entry) {
                            final idx = entry.key;
                            final pt = entry.value;
                            return Marker(
                              point: pt,
                              width: 26,
                              height: 26,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: const Color(0xFFE54E4E),
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white, width: 2),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  '${idx + 1}',
                                  style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.bold),
                                ),
                              ),
                            );
                          }),

                        // 1. User's Laptop / Mobile Realtime Location Marker
                        Marker(
                          point: currentPos,
                          width: 60,
                          height: 60,
                          child: GestureDetector(
                            onTap: () {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Your Location: $_locationAddress'),
                                  backgroundColor: const Color(0xFF080808),
                                  duration: const Duration(seconds: 3),
                                ),
                              );
                            },
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                // Pulsing radar ring
                                Container(
                                  width: 50,
                                  height: 50,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: (_isInHazardZone ? const Color(0xFFE54E4E) : const Color(0xFFF5BD00)).withOpacity(0.28),
                                    border: Border.all(
                                      color: _isInHazardZone ? const Color(0xFFE54E4E) : const Color(0xFFF5BD00),
                                      width: 1.5,
                                    ),
                                  ),
                                ),
                                // Center device marker
                                Container(
                                  width: 32,
                                  height: 32,
                                  decoration: BoxDecoration(
                                    color: _isInHazardZone ? const Color(0xFFB42318) : const Color(0xFF080808),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: _isInHazardZone ? Colors.white : const Color(0xFFF5BD00),
                                      width: 2.5,
                                    ),
                                    boxShadow: [
                                      BoxShadow(color: Colors.black.withOpacity(0.35), blurRadius: 6, offset: const Offset(0, 2)),
                                    ],
                                  ),
                                  child: Icon(
                                    Icons.person_pin_circle_rounded,
                                    color: _isInHazardZone ? Colors.white : const Color(0xFFF5BD00),
                                    size: 20,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),

                        // 2. Dynamic Workers on the map
                        ...workerMarkers.map((w) {
                          final name = w['name'] as String;
                          final role = w['role'] as String;
                          final initials = name.isNotEmpty
                              ? (name.length >= 2 ? name.substring(0, 2).toUpperCase() : name.toUpperCase())
                              : 'W';
                          return Marker(
                            point: LatLng(w['lat'] as double, w['lon'] as double),
                            width: 38,
                            height: 38,
                            child: Tooltip(
                              message: '$name ($role)',
                              child: Container(
                                decoration: BoxDecoration(
                                  color: w['color'] as Color,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white, width: 2),
                                  boxShadow: [
                                    BoxShadow(color: Colors.black.withOpacity(0.25), blurRadius: 4, offset: const Offset(0, 2)),
                                  ],
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  initials,
                                  style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold),
                                ),
                              ),
                            ),
                          );
                        }),
                      ],
                    ),
                  ],
                )
              else
                // Architectural Site Map Blueprint with Custom Hazard Zones & Present Location
                SiteMapWidget(
                  isCompact: false,
                  presentLocation: _currentPosition,
                  isInHazardZone: _isInHazardZone,
                  transformationController: _siteTransformCtrl,
                ),

              // Floating Real-Time Address Card (Top)
              Positioned(
                top: 14,
                left: 14,
                right: 14,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFFE4E7EC)),
                        boxShadow: [
                          BoxShadow(color: Colors.black.withOpacity(0.10), blurRadius: 12, offset: const Offset(0, 4)),
                        ],
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFF4C9),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.my_location_rounded, color: Color(0xFFA77D00), size: 20),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    const Text('Device Live Location', style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 13.5, color: Color(0xFF162536))),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFE5F5EF),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: const Text('REALTIME', style: TextStyle(fontFamily: 'Manrope', color: Color(0xFF288366), fontSize: 9.5, fontWeight: FontWeight.bold)),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                _isLoadingLocation
                                    ? const Row(
                                        children: [
                                          SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFA77D00))),
                                          SizedBox(width: 6),
                                          Text('Acquiring coordinates...', style: TextStyle(fontFamily: 'Manrope', fontSize: 11.5, color: Color(0xFF88939E))),
                                        ],
                                      )
                                    : Text(
                                        _locationAddress,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontFamily: 'Manrope', fontSize: 12.5, color: Color(0xFF475467), height: 1.25),
                                      ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Refresh Location',
                            icon: const Icon(Icons.refresh_rounded, size: 20, color: Color(0xFF667085)),
                            onPressed: _fetchLocation,
                          ),
                        ],
                      ),
                    ),

                    // Hazard Zone Breach Alert Banner
                    if (_isInHazardZone) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFB42318),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white.withOpacity(0.5), width: 1.5),
                          boxShadow: [
                            BoxShadow(color: const Color(0xFFE54E4E).withOpacity(0.45), blurRadius: 16, offset: const Offset(0, 4)),
                          ],
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.notifications_active_rounded, color: Colors.white, size: 24),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Text(
                                    'HAZARD ZONE ALERT!',
                                    style: TextStyle(fontFamily: 'Manrope', color: Colors.white, fontWeight: FontWeight.w900, fontSize: 13),
                                  ),
                                  Text(
                                    'You entered "${_activeHazardZoneName ?? 'Hazard Zone'}". Exit immediately.',
                                    style: const TextStyle(fontFamily: 'Manrope', color: Colors.white, fontSize: 11.5),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton(
                              onPressed: () {
                                setState(() {
                                  _buzzerMuted = !_buzzerMuted;
                                });
                                if (_buzzerMuted) {
                                  _stopBuzzer();
                                } else {
                                  _startBuzzer();
                                }
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.white,
                                foregroundColor: const Color(0xFFB42318),
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                minimumSize: Size.zero,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              child: Text(
                                _buzzerMuted ? 'Unmute' : 'Stop Buzzer',
                                style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 11.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              // Drawing Mode Action Bar (Bottom)
              if (_showOsm && _isDrawingZone)
                Positioned(
                  left: 16,
                  right: 72,
                  bottom: 68,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF080808).withOpacity(0.94),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFF5BD00).withOpacity(0.6)),
                      boxShadow: [
                        BoxShadow(color: Colors.black.withOpacity(0.3), blurRadius: 12),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Tap 4 corners of square zone (${_draftPolygonPoints.length}/4)',
                          style: const TextStyle(fontFamily: 'Manrope', color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            TextButton(
                              onPressed: _draftPolygonPoints.isEmpty
                                  ? null
                                  : () => setState(() => _draftPolygonPoints.removeLast()),
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFFF5BD00),
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                minimumSize: Size.zero,
                              ),
                              child: const Text('Undo', style: TextStyle(fontFamily: 'Manrope', fontSize: 12, fontWeight: FontWeight.bold)),
                            ),
                            TextButton(
                              onPressed: () => setState(() {
                                _isDrawingZone = false;
                                _draftPolygonPoints.clear();
                              }),
                              style: TextButton.styleFrom(
                                foregroundColor: Colors.white70,
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                minimumSize: Size.zero,
                              ),
                              child: const Text('Cancel', style: TextStyle(fontFamily: 'Manrope', fontSize: 12)),
                            ),
                            const Spacer(),
                            ElevatedButton(
                              onPressed: _draftPolygonPoints.length == 4 ? _showSaveZoneDialog : null,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFFE54E4E),
                                disabledBackgroundColor: Colors.grey.shade700,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                minimumSize: Size.zero,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              child: const Text('Save Zone', style: TextStyle(fontFamily: 'Manrope', fontSize: 12, fontWeight: FontWeight.bold)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),

              // Floating Map Controls (Bottom Right)
              Positioned(
                right: 16,
                bottom: 24,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_showOsm && appData.customHazardZones.isNotEmpty) ...[
                      FloatingActionButton.small(
                        heroTag: 'manage_zones_btn',
                        tooltip: 'Delete Drawn Zones',
                        backgroundColor: const Color(0xFFE54E4E),
                        foregroundColor: Colors.white,
                        elevation: 4,
                        onPressed: _showManageZonesSheet,
                        child: const Icon(Icons.delete_sweep_rounded, size: 20),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (_showOsm) ...[
                      FloatingActionButton.small(
                        heroTag: 'draw_zone_btn',
                        tooltip: _isDrawingZone ? 'Exit Draw Mode' : 'Draw Hazard Zone',
                        backgroundColor: _isDrawingZone ? const Color(0xFFE54E4E) : const Color(0xFF080808),
                        foregroundColor: _isDrawingZone ? Colors.white : const Color(0xFFF5BD00),
                        elevation: 4,
                        onPressed: () {
                          setState(() {
                            _isDrawingZone = !_isDrawingZone;
                            if (!_isDrawingZone) _draftPolygonPoints.clear();
                          });
                        },
                        child: Icon(_isDrawingZone ? Icons.close : Icons.draw_rounded, size: 20),
                      ),
                      const SizedBox(height: 8),
                    ],
                    FloatingActionButton.small(
                      heroTag: 'recenter_btn',
                      backgroundColor: Colors.white,
                      foregroundColor: const Color(0xFF162536),
                      elevation: 4,
                      onPressed: _recenter,
                      child: const Icon(Icons.gps_fixed, size: 20),
                    ),
                    const SizedBox(height: 8),
                    FloatingActionButton.small(
                      heroTag: 'zoom_in_btn',
                      backgroundColor: Colors.white,
                      foregroundColor: const Color(0xFF162536),
                      elevation: 4,
                      onPressed: () {
                        if (_showOsm) {
                          _mapController.move(_mapController.camera.center, _mapController.camera.zoom + 1);
                        } else {
                          _zoomSite(1.25);
                        }
                      },
                      child: const Icon(Icons.add, size: 20),
                    ),
                    const SizedBox(height: 8),
                    FloatingActionButton.small(
                      heroTag: 'zoom_out_btn',
                      backgroundColor: Colors.white,
                      foregroundColor: const Color(0xFF162536),
                      elevation: 4,
                      onPressed: () {
                        if (_showOsm) {
                          _mapController.move(_mapController.camera.center, _mapController.camera.zoom - 1);
                        } else {
                          _zoomSite(0.8);
                        }
                      },
                      child: const Icon(Icons.remove, size: 20),
                    ),
                  ],
                ),
              ),

              // Map Legend Badge (Bottom Left)
              Positioned(
                left: 16,
                bottom: 24,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF080808).withOpacity(0.88),
                    borderRadius: BorderRadius.circular(8),
                    boxShadow: [
                      BoxShadow(color: Colors.black.withOpacity(0.18), blurRadius: 8),
                    ],
                  ),
                  child: Row(
                    children: [
                      Container(width: 8, height: 8, decoration: const BoxDecoration(color: Color(0xFFF5BD00), shape: BoxShape.circle)),
                      const SizedBox(width: 5),
                      const Text('You', style: TextStyle(fontFamily: 'Manrope', color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold)),
                      const SizedBox(width: 10),
                      Container(width: 8, height: 8, decoration: const BoxDecoration(color: Color(0xFF203756), shape: BoxShape.circle)),
                      const SizedBox(width: 5),
                      const Text('Workers', style: TextStyle(fontFamily: 'Manrope', color: Colors.white70, fontSize: 11.5)),
                      const SizedBox(width: 10),
                      Container(width: 8, height: 8, decoration: const BoxDecoration(color: Color(0xFFE54E4E), shape: BoxShape.rectangle)),
                      const SizedBox(width: 5),
                      const Text('Hazard', style: TextStyle(fontFamily: 'Manrope', color: Colors.white70, fontSize: 11.5)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ==========================================
// 4. ZONES VIEW (Dynamic User Add & Update)
// ==========================================
class ZonesView extends StatefulWidget {
  const ZonesView({super.key});

  @override
  State<ZonesView> createState() => _ZonesViewState();
}

class _ZonesViewState extends State<ZonesView> {
  void _showZoneDialog({int? editIndex, Map<String, dynamic>? existingZone}) {
    final isEditing = editIndex != null && existingZone != null;
    final titleCtrl = TextEditingController(text: isEditing ? existingZone['title'] : '');
    final descCtrl = TextEditingController(text: isEditing ? existingZone['desc'] : '');
    final workersCtrl = TextEditingController(text: isEditing ? '${existingZone['workers'] ?? 0}' : '0');
    String status = isEditing ? existingZone['status'] : 'Active';

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              backgroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF4C9),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.layers_outlined, color: Color(0xFFA77D00), size: 22),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    isEditing ? 'Edit Safety Zone' : 'Create Safety Zone',
                    style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: titleCtrl,
                      decoration: const InputDecoration(labelText: 'Zone Name', hintText: 'e.g. Zone A — Foundation', border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: descCtrl,
                      decoration: const InputDecoration(labelText: 'Safety Rules / Desc', hintText: 'e.g. PPE required, Standard', border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: workersCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Assigned Workers', border: OutlineInputBorder()),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: status,
                            decoration: const InputDecoration(labelText: 'Status', border: OutlineInputBorder()),
                            items: const [
                              DropdownMenuItem(value: 'Active', child: Text('Active')),
                              DropdownMenuItem(value: 'Alert', child: Text('Alert')),
                              DropdownMenuItem(value: 'Inactive', child: Text('Inactive')),
                            ],
                            onChanged: (val) {
                              if (val != null) setDialogState(() => status = val);
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              actions: [
                if (isEditing)
                  TextButton(
                    onPressed: () {
                      Provider.of<AppDataProvider>(context, listen: false).removeZone(editIndex);
                      Navigator.pop(ctx);
                    },
                    child: const Text('Delete', style: TextStyle(color: Colors.red)),
                  ),
                OutlinedButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: () {
                    final title = titleCtrl.text.trim();
                    if (title.isEmpty) return;
                    final appData = Provider.of<AppDataProvider>(context, listen: false);
                    final workerCount = int.tryParse(workersCtrl.text.trim()) ?? 0;

                    Color zoneColor;
                    if (status == 'Alert') {
                      zoneColor = const Color(0xFF9A5555);
                    } else if (status == 'Inactive') {
                      zoneColor = const Color(0xFF737C83);
                    } else {
                      zoneColor = const Color(0xFF42745F);
                    }

                    final zoneData = {
                      'title': title,
                      'desc': descCtrl.text.trim().isEmpty ? 'Standard Safety Zone' : descCtrl.text.trim(),
                      'workers': '$workerCount workers',
                      'status': status,
                      'tone': status == 'Alert' ? 'red' : (status == 'Active' ? 'green' : 'gray'),
                      'color': zoneColor,
                    };

                    if (isEditing) {
                      appData.updateZone(editIndex, zoneData);
                    } else {
                      appData.addZone(zoneData);
                    }
                    Navigator.pop(ctx);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFF5BD00),
                    foregroundColor: const Color(0xFF111111),
                  ),
                  child: Text(isEditing ? 'Save' : 'Create', style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final appData = Provider.of<AppDataProvider>(context);
    final zones = appData.zones;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Zones', style: TextStyle(fontFamily: 'Manrope', fontSize: 22, fontWeight: FontWeight.bold, color: Color(0xFF162536))),
                  const Text('Site boundaries & safety rules', style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF7A8794))),
                ],
              ),
              ElevatedButton.icon(
                onPressed: () => _showZoneDialog(),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Create zone', style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFF5BD00),
                  foregroundColor: const Color(0xFF111111),
                  elevation: 1,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (zones.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFE2E7EB)),
              ),
              child: Column(
                children: [
                  const Icon(Icons.layers_clear_outlined, size: 48, color: Color(0xFF9AA4AD)),
                  const SizedBox(height: 12),
                  const Text(
                    'No safety zones added',
                    style: TextStyle(fontFamily: 'Manrope', fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF2B3949)),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Tap "Create zone" to register safety boundaries and site areas.',
                    style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF788591)),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: () => _showZoneDialog(),
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('Add First Zone', style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFF5BD00),
                      foregroundColor: const Color(0xFF111111),
                    ),
                  ),
                ],
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: zones.length,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final z = zones[index];
                return Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFE2E7EB)),
                  ),
                  child: Column(
                    children: [
                      Container(
                        height: 70,
                        decoration: BoxDecoration(
                          color: z['color'] as Color? ?? const Color(0xFF42745F),
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(13)),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: [
                            const Icon(Icons.layers_outlined, color: Colors.white70, size: 28),
                            const Spacer(),
                            Text(
                              z['workers'].toString().split(' ')[0],
                              style: const TextStyle(fontFamily: 'Manrope', fontSize: 22, fontWeight: FontWeight.bold, color: Colors.white),
                            ),
                            const SizedBox(width: 4),
                            const Text('workers', style: TextStyle(fontFamily: 'Manrope', color: Colors.white70, fontSize: 12.5)),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(z['title'] as String? ?? 'Zone', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15.0)),
                                  Text(z['desc'] as String? ?? '', style: const TextStyle(fontSize: 12.5, color: Color(0xFF8A95A0))),
                                ],
                              ),
                            ),
                            Row(
                              children: [
                                StatusPill(status: z['status'] as String? ?? 'Active', tone: z['tone'] as String? ?? 'green'),
                                const SizedBox(width: 8),
                                IconButton(
                                  icon: const Icon(Icons.edit_outlined, size: 18, color: Color(0xFF8A95A0)),
                                  onPressed: () => _showZoneDialog(editIndex: index, existingZone: z),
                                  tooltip: 'Edit Zone',
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

// ==========================================
// 5. MACHINES VIEW (Dynamic User Add & Update)
// ==========================================
class MachinesView extends StatefulWidget {
  const MachinesView({super.key});

  @override
  State<MachinesView> createState() => _MachinesViewState();
}

class _MachinesViewState extends State<MachinesView> {
  void _showMachineDialog({int? editIndex, Map<String, dynamic>? existingMachine}) {
    final isEditing = editIndex != null && existingMachine != null;
    final nameCtrl = TextEditingController(text: isEditing ? existingMachine['name'] : '');
    final typeCtrl = TextEditingController(text: isEditing ? existingMachine['type'] : '');
    final locCtrl = TextEditingController(text: isEditing ? existingMachine['loc'] : '');
    final hoursCtrl = TextEditingController(text: isEditing ? existingMachine['hours'] : '1,200 h');
    final tempCtrl = TextEditingController(text: isEditing ? '${existingMachine['temp']}' : '65.0');
    final loadCtrl = TextEditingController(text: isEditing ? '${existingMachine['load']}' : '50.0');
    final ampsCtrl = TextEditingController(text: isEditing ? '${existingMachine['currentAmps']}' : '35.0');
    String status = isEditing ? existingMachine['status'] : 'Running';

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              backgroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF4C9),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.precision_manufacturing_outlined, color: Color(0xFFA77D00), size: 22),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    isEditing ? 'Edit Machine Fleet' : 'Add New Machine',
                    style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(labelText: 'Machine Name', hintText: 'e.g. Excavator EX-204', border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: typeCtrl,
                            decoration: const InputDecoration(labelText: 'Model / Type', hintText: 'e.g. CAT 320', border: OutlineInputBorder()),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: locCtrl,
                            decoration: const InputDecoration(labelText: 'Location / Zone', hintText: 'e.g. North yard', border: OutlineInputBorder()),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: tempCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Temp (°C)', border: OutlineInputBorder()),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: loadCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Load (%)', border: OutlineInputBorder()),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: ampsCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'Amps (A)', border: OutlineInputBorder()),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: hoursCtrl,
                            decoration: const InputDecoration(labelText: 'Runtime Hours', hintText: 'e.g. 2,450 h', border: OutlineInputBorder()),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: status,
                            decoration: const InputDecoration(labelText: 'Status', border: OutlineInputBorder()),
                            items: const [
                              DropdownMenuItem(value: 'Running', child: Text('Running')),
                              DropdownMenuItem(value: 'Idle', child: Text('Idle')),
                              DropdownMenuItem(value: 'Service due', child: Text('Service due')),
                              DropdownMenuItem(value: 'Offline', child: Text('Offline')),
                            ],
                            onChanged: (val) {
                              if (val != null) setDialogState(() => status = val);
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              actions: [
                if (isEditing)
                  TextButton(
                    onPressed: () {
                      Provider.of<AppDataProvider>(context, listen: false).removeMachine(editIndex);
                      Navigator.pop(ctx);
                    },
                    child: const Text('Delete', style: TextStyle(color: Colors.red)),
                  ),
                OutlinedButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: () {
                    final name = nameCtrl.text.trim();
                    if (name.isEmpty) return;
                    final tempVal = double.tryParse(tempCtrl.text.trim()) ?? 50.0;
                    final loadVal = double.tryParse(loadCtrl.text.trim()) ?? 50.0;
                    final ampsVal = double.tryParse(ampsCtrl.text.trim()) ?? 25.0;
                    final appData = Provider.of<AppDataProvider>(context, listen: false);

                    final machineData = {
                      'name': name,
                      'type': typeCtrl.text.trim().isEmpty ? 'Heavy Equipment' : typeCtrl.text.trim(),
                      'loc': locCtrl.text.trim().isEmpty ? 'Main Yard' : locCtrl.text.trim(),
                      'status': status,
                      'tone': status == 'Running' ? 'green' : (status == 'Idle' ? 'amber' : (status == 'Service due' ? 'red' : 'gray')),
                      'hours': hoursCtrl.text.trim().isEmpty ? '0 h' : hoursCtrl.text.trim(),
                      'temp': tempVal,
                      'load': loadVal,
                      'currentAmps': ampsVal,
                    };

                    if (isEditing) {
                      appData.updateMachine(editIndex, machineData);
                    } else {
                      appData.addMachine(machineData);
                    }
                    Navigator.pop(ctx);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFF5BD00),
                    foregroundColor: const Color(0xFF111111),
                  ),
                  child: Text(isEditing ? 'Save' : 'Add', style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final appData = Provider.of<AppDataProvider>(context);
    final firebaseProvider = Provider.of<FirebaseTelemetryProvider>(context);
    final payload = firebaseProvider.latestPayload;

    if (payload != null && payload['sensors'] is Map) {
      final sensors = Map<String, dynamic>.from(payload['sensors'] as Map);
      final liveTemp = (sensors['temperature'] as num?)?.toDouble();
      final liveAmb = (sensors['ambient_temperature'] as num?)?.toDouble();
      final liveGas = (sensors['gas_value'] as num?)?.toInt();
      final liveStatus = (sensors['machine_status'] ?? 'Normal').toString();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        appData.upsertLiveMachine1(
          temp: liveTemp,
          ambientTemp: liveAmb,
          gas: liveGas,
          machineStatus: liveStatus,
        );
      });
    }

    final machines = appData.machines;

    final runningCount = machines.where((m) => m['status'] == 'Running').length;
    final idleCount = machines.where((m) => m['status'] == 'Idle').length;
    final dueCount = machines.where((m) => m['status'] == 'Service due').length;
    final offCount = machines.where((m) => m['status'] == 'Offline').length;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Machines', style: TextStyle(fontFamily: 'Manrope', fontSize: 22, fontWeight: FontWeight.bold, color: Color(0xFF162536))),
                  const Text('Fleet status, telemetry & maintenance', style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF7A8794))),
                ],
              ),
              ElevatedButton.icon(
                onPressed: () => _showMachineDialog(),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Add machine', style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFF5BD00),
                  foregroundColor: const Color(0xFF111111),
                  elevation: 1,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Dynamic summary counters
          Row(
            children: [
              _counter('Running', '$runningCount', const Color(0xFF288366)),
              const SizedBox(width: 8),
              _counter('Idle', '$idleCount', const Color(0xFFC38625)),
              const SizedBox(width: 8),
              _counter('Due', '$dueCount', const Color(0xFFD84242)),
              const SizedBox(width: 8),
              _counter('Off', '$offCount', const Color(0xFF737C83)),
            ],
          ),
          const SizedBox(height: 16),
          if (payload != null && payload['sensors'] is Map) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF101D2B),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: (payload['sensors']?['machine_status']?.toString().toLowerCase() == 'warning')
                      ? const Color(0xFFE54E4E)
                      : const Color(0xFF38A77D),
                  width: 1.2,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.precision_manufacturing_rounded, color: Color(0xFFF5BD00), size: 18),
                      const SizedBox(width: 8),
                      const Text(
                        'Machine 1 • Live Hardware',
                        style: TextStyle(fontFamily: 'Manrope', color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.bold),
                      ),
                      const Spacer(),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: (payload['sensors']?['machine_status']?.toString().toLowerCase() == 'warning')
                              ? const Color(0xFFE54E4E).withOpacity(0.22)
                              : const Color(0xFF38A77D).withOpacity(0.22),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${payload['sensors']?['machine_status'] ?? 'Normal'}',
                          style: TextStyle(
                            color: (payload['sensors']?['machine_status']?.toString().toLowerCase() == 'warning')
                                ? const Color(0xFFFF7A7A)
                                : const Color(0xFF69D0A8),
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      Column(
                        children: [
                          Text('${payload['sensors']?['temperature'] ?? '--'} °C', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)),
                          const Text('OBJ TEMP', style: TextStyle(color: Color(0xFF8A95A2), fontSize: 10.5)),
                        ],
                      ),
                      Column(
                        children: [
                          Text('${payload['sensors']?['ambient_temperature'] ?? '--'} °C', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)),
                          const Text('AMB TEMP', style: TextStyle(color: Color(0xFF8A95A2), fontSize: 10.5)),
                        ],
                      ),
                      Column(
                        children: [
                          Text('${payload['sensors']?['gas_value'] ?? '--'}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)),
                          const Text('GAS LEVEL', style: TextStyle(color: Color(0xFF8A95A2), fontSize: 10.5)),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
          if (machines.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFE2E7EB)),
              ),
              child: Column(
                children: [
                  const Icon(Icons.precision_manufacturing_outlined, size: 48, color: Color(0xFF9AA4AD)),
                  const SizedBox(height: 12),
                  const Text(
                    'No machines found',
                    style: TextStyle(fontFamily: 'Manrope', fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF2B3949)),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Tap "Add machine" to enter machinery and realtime sensor parameters.',
                    style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF788591)),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: () => _showMachineDialog(),
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('Add First Machine', style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFF5BD00),
                      foregroundColor: const Color(0xFF111111),
                    ),
                  ),
                ],
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: machines.length,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final m = machines[index];
                final temp = (m['temp'] as num?)?.toDouble() ?? 0.0;
                final load = (m['load'] as num?)?.toDouble() ?? 0.0;
                final isOverheat = temp >= 80.0;
                final isHighLoad = load >= 85.0;

                return Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: isOverheat || isHighLoad ? const Color(0xFFFFC5C5) : const Color(0xFFE2E7EB),
                      width: isOverheat || isHighLoad ? 1.5 : 1.0,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: isOverheat ? const Color(0xFFD84242).withOpacity(0.06) : Colors.black.withOpacity(0.02),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      // Machine Header Info
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: isOverheat ? const Color(0xFFFDEAEA) : const Color(0xFFE9EDF0),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                Icons.precision_manufacturing,
                                color: isOverheat ? const Color(0xFFD84242) : const Color(0xFF566574),
                                size: 22,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    m['name'] as String? ?? 'Machine',
                                    style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 14.5, color: Color(0xFF162536)),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${m['type']} · ${m['loc']}',
                                    style: const TextStyle(fontFamily: 'Manrope', fontSize: 12.5, color: Color(0xFF8A95A0)),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Runtime: ${m['hours']}',
                                    style: const TextStyle(fontFamily: 'Manrope', fontSize: 11.5, color: Color(0xFF596676)),
                                  ),
                                ],
                              ),
                            ),
                            StatusPill(status: m['status'] as String? ?? 'Offline', tone: m['tone'] as String? ?? 'gray'),
                            IconButton(
                              icon: const Icon(Icons.edit_outlined, size: 18, color: Color(0xFF8A95A0)),
                              onPressed: () => _showMachineDialog(editIndex: index, existingMachine: m),
                              tooltip: 'Edit Machine',
                            ),
                          ],
                        ),
                      ),

                      // Machine Real-time Telemetry Bar: Temperature & Current Load
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: const BoxDecoration(
                          color: Color(0xFFF9FAFB),
                          borderRadius: BorderRadius.vertical(bottom: Radius.circular(13)),
                          border: Border(top: BorderSide(color: Color(0xFFEAECF0))),
                        ),
                        child: Row(
                          children: [
                            // 1. Temperature Telemetry
                            Expanded(
                              child: Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: isOverheat ? const Color(0xFFFDEAEA) : const Color(0xFFFFF4C9),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Icon(
                                      Icons.thermostat_rounded,
                                      size: 16,
                                      color: isOverheat ? const Color(0xFFD84242) : const Color(0xFFB78103),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'TEMPERATURE',
                                        style: TextStyle(fontFamily: 'Manrope', fontSize: 9.5, fontWeight: FontWeight.bold, color: Color(0xFF667085), letterSpacing: 0.6),
                                      ),
                                      Row(
                                        children: [
                                          Text(
                                            '$temp °C',
                                            style: TextStyle(
                                              fontFamily: 'Manrope',
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.bold,
                                              color: isOverheat ? const Color(0xFFD84242) : const Color(0xFF162536),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            isOverheat ? 'High' : 'Normal',
                                            style: TextStyle(
                                              fontFamily: 'Manrope',
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w600,
                                              color: isOverheat ? const Color(0xFFD84242) : const Color(0xFF288366),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),

                            Container(width: 1, height: 32, color: const Color(0xFFEAECF0)),

                            // 2. Current Load Value Telemetry
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(left: 10),
                                child: Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(6),
                                      decoration: BoxDecoration(
                                        color: isHighLoad ? const Color(0xFFFDEAEA) : const Color(0xFFE5F5EF),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Icon(
                                        Icons.electric_meter_outlined,
                                        size: 16,
                                        color: isHighLoad ? const Color(0xFFD84242) : const Color(0xFF288366),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          'CURRENT LOAD',
                                          style: TextStyle(fontFamily: 'Manrope', fontSize: 9.5, fontWeight: FontWeight.bold, color: Color(0xFF667085), letterSpacing: 0.6),
                                        ),
                                        Row(
                                          children: [
                                            Text(
                                              '$load%',
                                              style: TextStyle(
                                                fontFamily: 'Manrope',
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.bold,
                                                color: isHighLoad ? const Color(0xFFD84242) : const Color(0xFF162536),
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              '(${m['currentAmps']} A)',
                                              style: const TextStyle(
                                                fontFamily: 'Manrope',
                                                fontSize: 10.5,
                                                color: Color(0xFF788591),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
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
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _counter(String label, String count, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFE1E6E9)),
        ),
        child: Column(
          children: [
            Text(count, style: TextStyle(fontFamily: 'Manrope', fontSize: 16, fontWeight: FontWeight.bold, color: color)),
            Text(label, style: const TextStyle(fontSize: 10.5, color: Color(0xFF788591))),
          ],
        ),
      ),
    );
  }
}

// ==========================================
// 6. ALERTS VIEW (Dynamic User Add & Trigger)
// ==========================================
class AlertsView extends StatefulWidget {
  const AlertsView({super.key});

  @override
  State<AlertsView> createState() => _AlertsViewState();
}

class _AlertsViewState extends State<AlertsView> {
  String _selectedFilter = 'All'; // 'All', 'Open', 'Critical', 'Resolved'

  void _showAlertFormDialog({int? editIndex, Map<String, dynamic>? existingAlert}) {
    final isEditing = editIndex != null && existingAlert != null;
    final titleCtrl = TextEditingController(text: isEditing ? existingAlert['title'] : '');
    final descCtrl = TextEditingController(text: isEditing ? existingAlert['desc'] : '');
    final workerCtrl = TextEditingController(text: isEditing ? existingAlert['worker'] : '');
    final locCtrl = TextEditingController(text: isEditing ? existingAlert['location'] : '');
    String severity = isEditing ? existingAlert['severity'] : 'Critical';
    String status = isEditing ? existingAlert['status'] : 'Open';

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              backgroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFDEAEA),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.add_alert_rounded, color: Color(0xFFD84242), size: 22),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    isEditing ? 'Edit Safety Alert' : 'Trigger Safety Alert',
                    style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: titleCtrl,
                      decoration: const InputDecoration(labelText: 'Alert Title', hintText: 'e.g. Hazardous Gas Spike Detected', border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: descCtrl,
                      maxLines: 2,
                      decoration: const InputDecoration(labelText: 'Description / Recommended Protocol', hintText: 'e.g. Worker area exceeded safety threshold.', border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: workerCtrl,
                            decoration: const InputDecoration(labelText: 'Worker Involved', hintText: 'e.g. Noah Williams', border: OutlineInputBorder()),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: locCtrl,
                            decoration: const InputDecoration(labelText: 'Zone / Location', hintText: 'e.g. Zone D · Crane radius', border: OutlineInputBorder()),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: severity,
                            decoration: const InputDecoration(labelText: 'Severity', border: OutlineInputBorder()),
                            items: const [
                              DropdownMenuItem(value: 'Critical', child: Text('Critical')),
                              DropdownMenuItem(value: 'Warning', child: Text('Warning')),
                              DropdownMenuItem(value: 'Info', child: Text('Info')),
                            ],
                            onChanged: (val) {
                              if (val != null) setDialogState(() => severity = val);
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: status,
                            decoration: const InputDecoration(labelText: 'Status', border: OutlineInputBorder()),
                            items: const [
                              DropdownMenuItem(value: 'Open', child: Text('Open')),
                              DropdownMenuItem(value: 'Acknowledged', child: Text('Acknowledged')),
                              DropdownMenuItem(value: 'Resolved', child: Text('Resolved')),
                            ],
                            onChanged: (val) {
                              if (val != null) setDialogState(() => status = val);
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              actions: [
                if (isEditing)
                  TextButton(
                    onPressed: () {
                      Provider.of<AppDataProvider>(context, listen: false).removeAlert(editIndex);
                      Navigator.pop(ctx);
                    },
                    child: const Text('Delete', style: TextStyle(color: Colors.red)),
                  ),
                OutlinedButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: () {
                    final title = titleCtrl.text.trim();
                    if (title.isEmpty) return;
                    final appData = Provider.of<AppDataProvider>(context, listen: false);

                    final alertData = {
                      'id': '#ALT-${1000 + DateTime.now().millisecond}',
                      'title': title,
                      'desc': descCtrl.text.trim().isEmpty ? 'Immediate safety team protocol advised.' : descCtrl.text.trim(),
                      'worker': workerCtrl.text.trim().isEmpty ? 'Unassigned' : workerCtrl.text.trim(),
                      'location': locCtrl.text.trim().isEmpty ? 'Main Yard' : locCtrl.text.trim(),
                      'severity': severity,
                      'status': status,
                      'tone': severity == 'Critical' ? 'red' : (severity == 'Warning' ? 'amber' : 'green'),
                      'time': 'Just now',
                    };

                    if (isEditing) {
                      appData.updateAlert(editIndex, alertData);
                    } else {
                      appData.addAlert(alertData);
                    }
                    Navigator.pop(ctx);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFF5BD00),
                    foregroundColor: const Color(0xFF111111),
                  ),
                  child: Text(isEditing ? 'Save' : 'Trigger Alert', style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final appData = Provider.of<AppDataProvider>(context);
    final allAlerts = appData.alerts;

    final openCount = allAlerts.where((a) => a['status'] == 'Open').length;
    final criticalCount = allAlerts.where((a) => a['severity'] == 'Critical' && a['status'] != 'Resolved').length;
    final resolvedCount = allAlerts.where((a) => a['status'] == 'Resolved').length;

    final filteredAlerts = allAlerts.where((a) {
      if (_selectedFilter == 'Open') return a['status'] == 'Open';
      if (_selectedFilter == 'Critical') return a['severity'] == 'Critical' && a['status'] != 'Resolved';
      if (_selectedFilter == 'Resolved') return a['status'] == 'Resolved';
      return true;
    }).toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Alerts', style: TextStyle(fontFamily: 'Manrope', fontSize: 22, fontWeight: FontWeight.bold, color: Color(0xFF162536))),
                  const Text('Review, acknowledge, and resolve safety events', style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF7A8794))),
                ],
              ),
              ElevatedButton.icon(
                onPressed: () => _showAlertFormDialog(),
                icon: const Icon(Icons.add_alert_rounded, size: 16),
                label: const Text('New alert', style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFF5BD00),
                  foregroundColor: const Color(0xFF111111),
                  elevation: 1,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // Filter Tabs
          Row(
            children: [
              InkWell(
                onTap: () => setState(() => _selectedFilter = 'All'),
                child: _filterButton('All (${allAlerts.length})', isSelected: _selectedFilter == 'All'),
              ),
              const SizedBox(width: 8),
              InkWell(
                onTap: () => setState(() => _selectedFilter = 'Open'),
                child: _filterButton('$openCount Open', isSelected: _selectedFilter == 'Open'),
              ),
              const SizedBox(width: 8),
              InkWell(
                onTap: () => setState(() => _selectedFilter = 'Critical'),
                child: _filterButton('$criticalCount Critical', isCritical: true, isSelected: _selectedFilter == 'Critical'),
              ),
              const SizedBox(width: 8),
              InkWell(
                onTap: () => setState(() => _selectedFilter = 'Resolved'),
                child: _filterButton('$resolvedCount Resolved', isSelected: _selectedFilter == 'Resolved'),
              ),
            ],
          ),
          const SizedBox(height: 16),

          if (filteredAlerts.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFE2E7EB)),
              ),
              child: Column(
                children: [
                  const Icon(Icons.notifications_off_outlined, size: 48, color: Color(0xFF9AA4AD)),
                  const SizedBox(height: 12),
                  const Text(
                    'No active alerts',
                    style: TextStyle(fontFamily: 'Manrope', fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF2B3949)),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'All systems operating within safe environmental tolerances.',
                    style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF788591)),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: () => _showAlertFormDialog(),
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('Add Test Alert', style: TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFF5BD00),
                      foregroundColor: const Color(0xFF111111),
                    ),
                  ),
                ],
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: filteredAlerts.length,
              separatorBuilder: (_, __) => const SizedBox(height: 14),
              itemBuilder: (context, index) {
                final a = filteredAlerts[index];
                final realIndex = allAlerts.indexOf(a);
                final isCrit = a['severity'] == 'Critical';
                final isResolved = a['status'] == 'Resolved';

                return Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: isCrit && !isResolved ? const Color(0xFFFFC5C5) : const Color(0xFFE8EBEE)),
                    boxShadow: [
                      BoxShadow(
                        color: isCrit && !isResolved ? const Color(0xFFD84242).withOpacity(0.06) : Colors.black.withOpacity(0.04),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: isCrit && !isResolved ? const Color(0xFFFDEAEA) : const Color(0xFFE5F5EF),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              isResolved ? Icons.check_circle_outline : Icons.warning_amber_rounded,
                              color: isCrit && !isResolved ? const Color(0xFFD34747) : const Color(0xFF288366),
                              size: 20,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    StatusPill(status: a['severity'] as String? ?? 'Info', tone: a['tone'] as String? ?? 'gray'),
                                    const SizedBox(width: 6),
                                    Text(
                                      'Status: ${a['status']}',
                                      style: TextStyle(fontFamily: 'Manrope', fontSize: 11.5, fontWeight: FontWeight.bold, color: isResolved ? const Color(0xFF288366) : const Color(0xFFB78103)),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  a['title'] as String? ?? 'Safety Event',
                                  style: const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.bold, fontSize: 15),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.edit_outlined, size: 18, color: Color(0xFF8A95A0)),
                            onPressed: () => _showAlertFormDialog(editIndex: realIndex, existingAlert: a),
                            tooltip: 'Edit Alert',
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        a['desc'] as String? ?? '',
                        style: const TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF6D7986), height: 1.4),
                      ),
                      const SizedBox(height: 12),
                      _specRow('Worker', a['worker'] as String? ?? 'Unassigned'),
                      _specRow('Location', a['location'] as String? ?? 'Yard'),
                      _specRow('Detected', a['time'] as String? ?? 'Just now'),
                      _specRow('Event ID', a['id'] as String? ?? '#ALT-100'),
                      const SizedBox(height: 14),
                      if (!isResolved)
                        Row(
                          children: [
                            Expanded(
                              child: ElevatedButton(
                                onPressed: () {
                                  appData.resolveAlert(realIndex);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Alert ${a['id']} marked as Resolved')),
                                  );
                                },
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF288366),
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                ),
                                child: const Text('Mark Resolved', style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, fontWeight: FontWeight.bold)),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton(
                                onPressed: () {
                                  appData.acknowledgeAlert(realIndex);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Alert ${a['id']} Acknowledged')),
                                  );
                                },
                                style: OutlinedButton.styleFrom(
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                  side: const BorderSide(color: Color(0xFFD9DFE5)),
                                ),
                                child: const Text('Acknowledge', style: TextStyle(fontFamily: 'Manrope', fontSize: 13.5, color: Color(0xFF4E5D6D))),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _filterButton(String text, {bool isSelected = false, bool isCritical = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: isSelected ? const Color(0xFFFFF4C9) : Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: isSelected ? const Color(0xFFDFBA00) : const Color(0xFFE1E6E9)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.bold,
          color: isCritical ? const Color(0xFFD34343) : (isSelected ? const Color(0xFF9B7400) : const Color(0xFF788591)),
        ),
      ),
    );
  }

  Widget _specRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(width: 80, child: Text(label, style: const TextStyle(fontSize: 12.5, color: Color(0xFF8B96A0)))),
          Text(value, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: Color(0xFF354353))),
        ],
      ),
    );
  }
}

// ==========================================
// COMMON HELPERS & SITE MAP WIDGET
// ==========================================
class StatusPill extends StatelessWidget {
  final String status;
  final String tone; // 'green', 'amber', 'red', 'gray'

  const StatusPill({super.key, required this.status, required this.tone});

  @override
  Widget build(BuildContext context) {
    Color bg;
    Color fg;
    switch (tone) {
      case 'red':
        bg = const Color(0xFFFDEAEA);
        fg = const Color(0xFFBD3E3E);
        break;
      case 'amber':
        bg = const Color(0xFFFFF3DD);
        fg = const Color(0xFFA87018);
        break;
      case 'gray':
        bg = const Color(0xFFEEF1F3);
        fg = const Color(0xFF687583);
        break;
      case 'green':
      default:
        bg = const Color(0xFFE7F4EF);
        fg = const Color(0xFF23785F);
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 5, height: 5, decoration: BoxDecoration(color: fg, shape: BoxShape.circle)),
          const SizedBox(width: 5),
          Text(status, style: TextStyle(fontFamily: 'Manrope', color: fg, fontSize: 11.5, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}

class SiteMapWidget extends StatelessWidget {
  final bool isCompact;
  final LatLng? presentLocation;
  final bool isInHazardZone;
  final TransformationController? transformationController;

  const SiteMapWidget({
    super.key,
    required this.isCompact,
    this.presentLocation,
    this.isInHazardZone = false,
    this.transformationController,
  });

  @override
  Widget build(BuildContext context) {
    final appData = Provider.of<AppDataProvider>(context);
    final zones = appData.zones;
    final workers = appData.workers;
    final customHazardZones = appData.customHazardZones;

    return Container(
      height: isCompact ? 220 : double.infinity,
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFFE7EBEA),
        borderRadius: BorderRadius.circular(10),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final h = constraints.maxHeight.isFinite ? constraints.maxHeight : (isCompact ? 220.0 : 400.0);

          if (zones.isEmpty && workers.isEmpty && customHazardZones.isEmpty && presentLocation == null) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  Icon(Icons.map_outlined, size: 36, color: Color(0xFF9AA4AD)),
                  SizedBox(height: 6),
                  Text(
                    'No zones or workers registered yet',
                    style: TextStyle(fontFamily: 'Manrope', fontSize: 12.5, color: Color(0xFF788591)),
                  ),
                ],
              ),
            );
          }

          // Compute geographic bounds for custom hazard zones & present location
          final allGeoPoints = <LatLng>[];
          if (presentLocation != null) allGeoPoints.add(presentLocation!);
          for (final z in customHazardZones) {
            allGeoPoints.addAll(z['points'] as List<LatLng>);
          }

          Offset projectPoint(LatLng p) {
            if (allGeoPoints.isEmpty) return Offset(w / 2, h / 2);
            double minLat = allGeoPoints.first.latitude;
            double maxLat = allGeoPoints.first.latitude;
            double minLon = allGeoPoints.first.longitude;
            double maxLon = allGeoPoints.first.longitude;
            for (final pt in allGeoPoints) {
              if (pt.latitude < minLat) minLat = pt.latitude;
              if (pt.latitude > maxLat) maxLat = pt.latitude;
              if (pt.longitude < minLon) minLon = pt.longitude;
              if (pt.longitude > maxLon) maxLon = pt.longitude;
            }
            const minSpan = 0.0012;
            final latSpan = (maxLat - minLat) < minSpan ? minSpan : (maxLat - minLat) * 1.35;
            final lonSpan = (maxLon - minLon) < minSpan ? minSpan : (maxLon - minLon) * 1.35;
            final centerLat = (minLat + maxLat) / 2;
            final centerLon = (minLon + maxLon) / 2;
            final padX = 28.0;
            final topPad = isCompact ? 20.0 : 95.0;
            final bottomPad = isCompact ? 34.0 : 54.0;
            final usableW = (w - padX * 2).clamp(40.0, w);
            final usableH = (h - topPad - bottomPad).clamp(40.0, h);

            final normX = (p.longitude - (centerLon - lonSpan / 2)) / lonSpan;
            final normY = 1.0 - (p.latitude - (centerLat - latSpan / 2)) / latSpan;
            return Offset(padX + normX * usableW, topPad + normY * usableH);
          }

          final projectedPolygons = customHazardZones.map((z) {
            final pts = (z['points'] as List<LatLng>).map(projectPoint).toList();
            return {'name': z['name'] as String, 'offsets': pts};
          }).toList();

          final Offset? projectedUser = presentLocation != null ? projectPoint(presentLocation!) : null;

          final mapCanvas = SizedBox(
            width: w,
            height: h,
            child: Stack(
              children: [
                // Background grid simulation
                Positioned.fill(
                  child: CustomPaint(
                    painter: SiteMapPainter(),
                  ),
                ),
              // Dynamic Zones rendering
              ...zones.asMap().entries.map((entry) {
                final i = entry.key;
                final z = entry.value;
                final leftRatio = 0.10 + (i % 3) * 0.30;
                final topRatio = 0.15 + (i ~/ 3) * 0.35;
                final title = z['title'] as String? ?? 'Zone';
                final color = z['color'] as Color? ?? const Color(0xFFB4BDBA);

                return _building(
                  title.toUpperCase(),
                  w * leftRatio,
                  h * topRatio,
                  w * 0.25,
                  h * 0.26,
                  color.withOpacity(0.35),
                );
              }),

              // Custom Drawn Hazardous Zone Boxes (Synced from OSM)
              if (projectedPolygons.isNotEmpty)
                Positioned.fill(
                  child: CustomPaint(
                    painter: SiteHazardPolygonPainter(
                      polygons: projectedPolygons.map((p) => p['offsets'] as List<Offset>).toList(),
                    ),
                  ),
                ),
              ...projectedPolygons.map((p) {
                final offsets = p['offsets'] as List<Offset>;
                if (offsets.isEmpty) return const SizedBox.shrink();
                double cx = 0, cy = 0;
                for (final o in offsets) {
                  cx += o.dx;
                  cy += o.dy;
                }
                cx /= offsets.length;
                cy /= offsets.length;
                return Positioned(
                  left: (cx - 50).clamp(8.0, (w - 108).clamp(8.0, w)),
                  top: (cy - 12).clamp(8.0, (h - 32).clamp(8.0, h)),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE54E4E).withOpacity(0.92),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 11),
                        const SizedBox(width: 3),
                        Text(
                          p['name'] as String,
                          style: const TextStyle(fontFamily: 'Manrope', color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  ),
                );
              }),

              // Dynamic Worker Pins
              ...workers.asMap().entries.map((entry) {
                final i = entry.key;
                final worker = entry.value;
                final xRatio = 0.15 + (i % 4) * 0.22;
                final yRatio = 0.20 + (i ~/ 4) * 0.28;
                final name = (worker['name'] as String? ?? 'W');
                final initial = name.isNotEmpty ? name[0] : 'W';
                final isAlert = (worker['gas'] as num? ?? 0) > 100 || worker['status'] == 'Alert';

                return _pin(
                  w * xRatio,
                  h * yRatio,
                  initial,
                  isAlert ? const Color(0xFFD84949) : const Color(0xFF278368),
                );
              }),

              // Present Location Marker on Site Blueprint
              if (projectedUser != null)
                Positioned(
                  left: projectedUser.dx - 20,
                  top: projectedUser.dy - 20,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: (isInHazardZone ? const Color(0xFFE54E4E) : const Color(0xFFF5BD00)).withOpacity(0.28),
                          border: Border.all(
                            color: isInHazardZone ? const Color(0xFFE54E4E) : const Color(0xFFF5BD00),
                            width: 1.5,
                          ),
                        ),
                      ),
                      Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: isInHazardZone ? const Color(0xFFB42318) : const Color(0xFF080808),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isInHazardZone ? Colors.white : const Color(0xFFF5BD00),
                            width: 2,
                          ),
                          boxShadow: [
                            BoxShadow(color: Colors.black.withOpacity(0.3), blurRadius: 5, offset: const Offset(0, 2)),
                          ],
                        ),
                        child: Icon(
                          Icons.person_pin_circle_rounded,
                          color: isInHazardZone ? Colors.white : const Color(0xFFF5BD00),
                          size: 16,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );

          return Stack(
            children: [
              Positioned.fill(
                child: InteractiveViewer(
                  transformationController: transformationController,
                  panEnabled: !isCompact,
                  scaleEnabled: !isCompact,
                  minScale: 0.5,
                  maxScale: 5.0,
                  boundaryMargin: const EdgeInsets.all(500),
                  clipBehavior: Clip.hardEdge,
                  child: mapCanvas,
                ),
              ),
              // Map legend (only shown in compact dashboard card; LiveTrackingView has its own legend)
              if (isCompact)
                Positioned(
                  left: 10,
                  bottom: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.92),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      children: [
                        if (presentLocation != null) ...[
                          _legendDot(const Color(0xFFF5BD00), 'You'),
                          const SizedBox(width: 8),
                        ],
                        _legendDot(const Color(0xFF278368), 'Active'),
                        const SizedBox(width: 8),
                        _legendDot(const Color(0xFFD84949), 'Hazard'),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _building(String title, double left, double top, double width, double height, Color color) {
    return Positioned(
      left: left,
      top: top,
      width: width,
      height: height,
      child: Container(
        decoration: BoxDecoration(
          color: color,
          border: Border.all(color: const Color(0xFFA4AFAC), width: 1.5),
          borderRadius: BorderRadius.circular(4),
          boxShadow: [
            BoxShadow(color: Colors.black.withOpacity(0.08), offset: const Offset(2, 2)),
          ],
        ),
        alignment: Alignment.center,
        child: Text(
          title,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.bold, color: Color(0xFF5D6A68)),
        ),
      ),
    );
  }

  Widget _pin(double x, double y, String label, Color color) {
    return Positioned(
      left: x,
      top: y,
      child: Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 1.5),
          boxShadow: [
            BoxShadow(color: Colors.black.withOpacity(0.2), blurRadius: 4, offset: const Offset(0, 2)),
          ],
        ),
        alignment: Alignment.center,
        child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.bold)),
      ),
    );
  }

  Widget _legendDot(Color color, String text) {
    return Row(
      children: [
        Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 4),
        Text(text, style: const TextStyle(fontSize: 9.5, color: Color(0xFF536170), fontWeight: FontWeight.w600)),
      ],
    );
  }
}

class SiteMapPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final roadPaint = Paint()
      ..color = const Color(0xFFCBD1D1)
      ..strokeWidth = 24
      ..style = PaintingStyle.stroke;

    final roadBorder = Paint()
      ..color = const Color(0xFFBDC5C5)
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;

    // Road A
    canvas.drawLine(Offset(-20, size.height * 0.52), Offset(size.width + 20, size.height * 0.44), roadPaint);
    canvas.drawLine(Offset(-20, size.height * 0.52 - 12), Offset(size.width + 20, size.height * 0.44 - 12), roadBorder);
    canvas.drawLine(Offset(-20, size.height * 0.52 + 12), Offset(size.width + 20, size.height * 0.44 + 12), roadBorder);

    // Road B
    canvas.drawLine(Offset(size.width * 0.65, -20), Offset(size.width * 0.60, size.height + 20), roadPaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class SiteHazardPolygonPainter extends CustomPainter {
  final List<List<Offset>> polygons;
  SiteHazardPolygonPainter({required this.polygons});

  @override
  void paint(Canvas canvas, Size size) {
    final fillPaint = Paint()
      ..color = const Color(0xFFE54E4E).withOpacity(0.28)
      ..style = PaintingStyle.fill;
    final strokePaint = Paint()
      ..color = const Color(0xFFE54E4E)
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke;

    for (final poly in polygons) {
      if (poly.length < 3) continue;
      final path = ui.Path()..moveTo(poly.first.dx, poly.first.dy);
      for (int i = 1; i < poly.length; i++) {
        path.lineTo(poly[i].dx, poly[i].dy);
      }
      path.close();
      canvas.drawPath(path, fillPaint);
      canvas.drawPath(path, strokePaint);
    }
  }

  @override
  bool shouldRepaint(covariant SiteHazardPolygonPainter oldDelegate) => true;
}
