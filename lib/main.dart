import 'dart:async';
import 'dart:convert'; // para base64Encode / base64Decode
import 'package:flutter/foundation.dart' show kIsWeb;
import 'dart:math'; // para el cálculo de distancias y máximos del mapeo
import 'dart:typed_data'; // para Uint8List (web-compatible)

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:light/light.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter_map_heatmap/flutter_map_heatmap.dart';

// ── FIREBASE ──────────────────────────────────
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart'; // ← Storage
import 'firebase_options.dart';

// ─────────────────────────────────────────────
//  ESTADO GLOBAL: perfil + tema + REGISTROS
//  (usuarioRegistrado y contrasenaRegistrada
//   fueron eliminados: ahora usa Firebase Auth)
// ─────────────────────────────────────────────
class DatosPerfil {
  final bool usaAvatar;
  final String? rutaImagen;   // Lo dejamos por compatibilidad (móvil), pero ya no lo usaremos
  final int iconoCode;
  final String? fotoUrl;      // ← NUEVO: URL de la imagen en Firebase Storage

  DatosPerfil({
    required this.usaAvatar,
    this.rutaImagen,
    required this.iconoCode,
    this.fotoUrl,             // ← nuevo parámetro
  });
}

// Modelo de datos para los problemas (sesión actual)
class RegistroProblema {
  final String id;
  final Uint8List imageBytes; // ← bytes (web + mobile compatible)
  final String descripcion;
  final String ubicacion;
  final String? storageUrl; // ← URL de Firebase Storage (opcional)

  RegistroProblema({
    required this.id,
    required this.imageBytes,
    required this.descripcion,
    required this.ubicacion,
    this.storageUrl,
  });
}

// ── MODELO DE DATOS PARA SENSORES (MAPA DE INFORMACIÓN) ──
class SensorDataPoint {
  final LatLng ubicacion;
  final double valor;
  final DateTime timestamp;
  final TipoSensor tipo;
  final UbicacionBache? ubicacionBache; // ← NUEVO: solo aplica a baches (vereda/calle)

  SensorDataPoint({
    required this.ubicacion,
    required this.valor,
    required this.tipo,
    this.ubicacionBache,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();
}

enum TipoSensor { luminosidad, baches }

// ── NUEVO: submenú del filtro "Baches" → "En la vereda" / "En la calle" ──
enum UbicacionBache { vereda, calle }

// ── REPOSITORIO DE DATOS REALES DE SENSORES (CON FILTRO DE DISTANCIA) ──
class SensorDataRepository {
  static final List<SensorDataPoint> datosLuminosidad = [];
  static final List<SensorDataPoint> datosBaches = [];

  static const int maxPuntos = 50;
  static const double distanciaMinimaMetros = 10.0;

  static double _distanciaEntre(LatLng a, LatLng b) {
    const double radioTierra = 6371000;
    double dLat = (b.latitude - a.latitude) * (pi / 180.0);
    double dLon = (b.longitude - a.longitude) * (pi / 180.0);
    double lat1 = a.latitude * (pi / 180.0);
    double lat2 = b.latitude * (pi / 180.0);

    double sinDLat = sin(dLat / 2);
    double sinDLon = sin(dLon / 2);

    double aH = sinDLat * sinDLat + cos(lat1) * cos(lat2) * sinDLon * sinDLon;
    double c = 2 * atan2(sqrt(aH), sqrt(1 - aH));

    return radioTierra * c;
  }

  static bool _debeGuardar(LatLng nuevaUbicacion, List<SensorDataPoint> lista) {
    if (lista.isEmpty) return true;

    final ultimo = lista.last;
    final distancia = _distanciaEntre(nuevaUbicacion, ultimo.ubicacion);
    return distancia >= distanciaMinimaMetros;
  }

  static LatLng _agregarVariacion(LatLng original) {
    final random = Random();
    double offsetLat = (random.nextDouble() - 0.5) * 0.0001;
    double offsetLng = (random.nextDouble() - 0.5) * 0.0001;
    return LatLng(
      original.latitude + offsetLat,
      original.longitude + offsetLng,
    );
  }

static Future<void> agregarDatoLuminosidad(SensorDataPoint dato) async {
    if (!_debeGuardar(dato.ubicacion, datosLuminosidad)) return;

    final datoVariado = SensorDataPoint(
      ubicacion: _agregarVariacion(dato.ubicacion),
      valor: dato.valor,
      tipo: dato.tipo,
    );

    datosLuminosidad.add(datoVariado);
    while (datosLuminosidad.length > maxPuntos) {
      datosLuminosidad.removeAt(0);
    }

    await FirebaseFirestore.instance.collection('sensores').add({
      'tipo': 'luminosidad',
      'valor': datoVariado.valor,
      'lat': datoVariado.ubicacion.latitude,
      'lng': datoVariado.ubicacion.longitude,
      'timestamp': datoVariado.timestamp,
      'usuarioId': FirebaseAuth.instance.currentUser?.uid,
    });
  }

static Future<void> agregarDatoBaches(SensorDataPoint dato) async {
    if (!_debeGuardar(dato.ubicacion, datosBaches)) return;

    final datoVariado = SensorDataPoint(
      ubicacion: _agregarVariacion(dato.ubicacion),
      valor: dato.valor,
      tipo: dato.tipo,
      ubicacionBache: dato.ubicacionBache,
    );

    datosBaches.add(datoVariado);
    while (datosBaches.length > maxPuntos) {
      datosBaches.removeAt(0);
    }

    await FirebaseFirestore.instance.collection('sensores').add({
      'tipo': 'baches',
      'valor': datoVariado.valor,
      'lat': datoVariado.ubicacion.latitude,
      'lng': datoVariado.ubicacion.longitude,
      'timestamp': datoVariado.timestamp,
      'usuarioId': FirebaseAuth.instance.currentUser?.uid,
      'ubicacionBache': datoVariado.ubicacionBache?.name, // 'vereda' o 'calle'
    });
  }

  static void limpiarDatos() {
    datosLuminosidad.clear();
    datosBaches.clear();
  }
}

final ValueNotifier<DatosPerfil> perfilNotifier = ValueNotifier(
  DatosPerfil(usaAvatar: true, iconoCode: Icons.person.codePoint),
);

final ValueNotifier<bool> isDarkModeNotifier = ValueNotifier(true);

// Lista local de problemas (imagen + datos de la sesión actual)
final ValueNotifier<List<RegistroProblema>> registrosNotifier = ValueNotifier([]);

// ─────────────────────────────────────────────
//  ROL DE ADMINISTRADOR
//  - esAdminNotifier: si la cuenta logueada TIENE el rol admin
//    (se define en Firestore, nunca desde la app)
//  - modoAdminNotifier: si el usuario admin activó la vista de
//    administrador (switch en Perfil). Solo tiene efecto si
//    esAdminNotifier ya es true.
// ─────────────────────────────────────────────
final ValueNotifier<bool> esAdminNotifier = ValueNotifier(false);
final ValueNotifier<bool> modoAdminNotifier = ValueNotifier(false);

/// Consulta el documento del usuario en Firestore (colección "usuarios")
/// y actualiza esAdminNotifier según el campo 'rol'.
/// Si el documento no existe todavía (primer login), lo crea con
/// rol: 'usuario' por defecto.
Future<void> verificarRolAdmin() async {
  final user = FirebaseAuth.instance.currentUser;
  if (user == null) {
    esAdminNotifier.value = false;
    // Sin usuario logueado: perfil por defecto (avatar genérico).
    perfilNotifier.value = DatosPerfil(usaAvatar: true, iconoCode: Icons.person.codePoint);
    return;
  }

  final ref = FirebaseFirestore.instance.collection('usuarios').doc(user.uid);

  try {
    final snap = await ref.get();

    if (!snap.exists) {
      // Primer login de este usuario: se crea con rol básico.
      await ref.set({
        'email': user.email,
        'nombre': user.displayName ?? user.email ?? 'Usuario',
        'rol': 'usuario',
        'creadoEn': DateTime.now(),
      });
      esAdminNotifier.value = false;
      perfilNotifier.value = DatosPerfil(usaAvatar: true, iconoCode: Icons.person.codePoint);
    } else {
      final data = snap.data();
      esAdminNotifier.value = (data?['rol'] == 'admin');
      // ── Perfil (foto/ícono) cargado desde Firestore, atado al uid ──
      // Firestore es la fuente de verdad; ya no se lee de SharedPreferences.
      perfilNotifier.value = DatosPerfil(
        usaAvatar: data?['usaAvatar'] ?? true,
        iconoCode: data?['iconoCode'] ?? Icons.person.codePoint,
        fotoUrl: data?['fotoUrl'],
      );
    }
  } catch (e) {
    // Si falla la consulta (sin conexión, etc.) no se otorgan
    // privilegios de admin por defecto.
    esAdminNotifier.value = false;
    perfilNotifier.value = DatosPerfil(usaAvatar: true, iconoCode: Icons.person.codePoint);
  }

  // Si perdió el rol admin (o nunca lo tuvo), apagamos también
  // el modo admin activo por las dudas.
  if (!esAdminNotifier.value) {
    modoAdminNotifier.value = false;
  }
}

// ─────────────────────────────────────────────
//  MAIN  (inicializa Firebase)
// ─────────────────────────────────────────────
void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // ── Inicializar Firebase ──
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  final prefs = await SharedPreferences.getInstance();

  // El perfil (usaAvatar/iconoCode/fotoUrl) ya NO se lee de SharedPreferences:
  // ahora es Firestore (usuarios/{uid}) la fuente de verdad, cargado en
  // verificarRolAdmin() una vez que se sabe qué usuario está logueado
  // (ver SplashPage). Acá solo dejamos el valor por defecto del notifier.
  isDarkModeNotifier.value = prefs.getBool('isDarkMode') ?? true;
  modoAdminNotifier.value = prefs.getBool('modoAdmin') ?? false;

  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  runApp(const MaphionApp());
}

// ─────────────────────────────────────────────
//  APP
// ─────────────────────────────────────────────
class MaphionApp extends StatelessWidget {
  const MaphionApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: isDarkModeNotifier,
      builder: (context, isDark, child) {
        SystemChrome.setSystemUIOverlayStyle(
          SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness:
                isDark ? Brightness.light : Brightness.dark,
            systemNavigationBarColor:
                isDark ? const Color(0xFF0B1020) : Colors.white,
            systemNavigationBarIconBrightness:
                isDark ? Brightness.light : Brightness.dark,
          ),
        );
        return MaterialApp(
          title: 'Maphion',
          debugShowCheckedModeBanner: false,
          themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
          theme: ThemeData(
            brightness: Brightness.light,
            scaffoldBackgroundColor: const Color(0xFFF5F7FA),
            fontFamily: 'Poppins',
            useMaterial3: true,
            colorScheme: const ColorScheme.light(
              primary: Color(0xFF4DB6AC),
              secondary: Color(0xFF00E5FF),
              surface: Colors.white,
            ),
          ),
          darkTheme: ThemeData(
            brightness: Brightness.dark,
            scaffoldBackgroundColor: const Color(0xFF0B1020),
            fontFamily: 'Poppins',
            useMaterial3: true,
            colorScheme: const ColorScheme.dark(
              primary: Color(0xFF4DB6AC),
              secondary: Color(0xFF00E5FF),
              surface: Color(0xFF101623),
            ),
          ),
          home: const SplashPage(),
        );
      },
    );
  }
}

// ─────────────────────────────────────────────
//  SPLASH (animación)
// ─────────────────────────────────────────────
class SplashPage extends StatefulWidget {
  const SplashPage({super.key});

  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _fade;
  late Animation<double> _scale;
  late Animation<double> _flash;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );
    _fade = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0.0, 0.45, curve: Curves.easeIn),
    );
    _scale = Tween<double>(begin: 1.18, end: 1.0).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0.0, 0.55, curve: Curves.easeOut),
      ),
    );
    _flash = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0.80, 1.0, curve: Curves.easeIn),
    );

    _ctrl.forward().then((_) async {
      if (!mounted) return;

      // ── Si ya hay sesión activa, ir directo al Dashboard ──
      final user = FirebaseAuth.instance.currentUser;
      if (user != null) {
        await verificarRolAdmin();
      }
      if (!mounted) return;
      final Widget destino = user != null
          ? DashboardPage(nombreUsuario: user.displayName ?? user.email ?? 'Usuario')
          : const AuthPage();

      Navigator.pushReplacement(
        context,
        PageRouteBuilder(
          transitionDuration: const Duration(milliseconds: 400),
          pageBuilder: (_, __, ___) => destino,
          transitionsBuilder: (_, anim, __, child) =>
              FadeTransition(opacity: anim, child: child),
        ),
      );
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = isDarkModeNotifier.value;
    return Scaffold(
      backgroundColor:
          isDark ? const Color(0xFF0B1020) : const Color(0xFFE0EAFC),
      body: AnimatedBuilder(
        animation: _ctrl,
        builder: (_, __) {
          return Stack(
            fit: StackFit.expand,
            children: [
              Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: isDark
                        ? [
                            const Color(0xFF0B1020),
                            const Color(0xFF101623),
                            const Color(0xFF1F4E5F),
                          ]
                        : [
                            const Color(0xFFE0EAFC),
                            const Color(0xFFCFDEF3),
                          ],
                  ),
                ),
              ),
              Center(
                child: Opacity(
                  opacity: _fade.value,
                  child: Transform.scale(
                    scale: _scale.value,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(32),
                      child: Image.asset(
                        'assets/logo_maphion.jpeg',
                        width: 160,
                        height: 160,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
              ),
              Opacity(
                opacity: _flash.value,
                child: Container(color: Colors.white),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  AUTH  (usa Firebase Authentication)
// ─────────────────────────────────────────────
class AuthPage extends StatefulWidget {
  const AuthPage({super.key});

  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  final emailController = TextEditingController();
  final passwordController = TextEditingController();
  bool ocultarPassword = true;
  bool _cargando = false;

  bool _esEmailValido(String email) => RegExp(
        r"^[a-zA-Z0-9.a-zA-Z0-9.!#$%&'*+-/=?^_`{|}~]+@[a-zA-Z0-9]+\.[a-zA-Z]+",
      ).hasMatch(email);

  // ── Inicio de sesión con correo y contraseña (Firebase) ──
  Future<void> iniciarSesion() async {
    final email = emailController.text.trim();
    final pass = passwordController.text.trim();

    if (email.isEmpty || pass.isEmpty) {
      _snack('Completá todos los campos');
      return;
    }
    if (!_esEmailValido(email)) {
      _snack('Ingresá un correo electrónico válido');
      return;
    }

    setState(() => _cargando = true);
    try {
      final credencial = await FirebaseAuth.instance
          .signInWithEmailAndPassword(email: email, password: pass);

      await verificarRolAdmin();

      if (!mounted) return;
      final user = credencial.user;
      Navigator.pushReplacement(
        context,
        PageRouteBuilder(
          transitionDuration: const Duration(milliseconds: 350),
          pageBuilder: (_, __, ___) => DashboardPage(
            nombreUsuario: user?.displayName ?? user?.email ?? email,
          ),
          transitionsBuilder: (_, anim, __, child) {
            final curved =
                CurvedAnimation(parent: anim, curve: Curves.easeInOut);
            return FadeTransition(
              opacity: curved,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0.05, 0),
                  end: Offset.zero,
                ).animate(curved),
                child: child,
              ),
            );
          },
        ),
      );
    } on FirebaseAuthException catch (e) {
      String mensaje = 'Error al iniciar sesión';
      if (e.code == 'user-not-found' ||
          e.code == 'wrong-password' ||
          e.code == 'invalid-credential') {
        mensaje = 'Correo o contraseña incorrectos';
      } else if (e.code == 'invalid-email') {
        mensaje = 'El formato del correo no es válido';
      } else if (e.code == 'too-many-requests') {
        mensaje = 'Demasiados intentos. Intentá más tarde';
      }
      _snack(mensaje);
    } finally {
      if (mounted) setState(() => _cargando = false);
    }
  }

// ── Inicio de sesión con Google (Popup en Web, Provider nativo en Android) ──
Future<void> _iniciarSesionConGoogle() async {
  setState(() => _cargando = true);
  try {
    final googleProvider = GoogleAuthProvider();
    final UserCredential credencial;

    if (kIsWeb) {
      credencial = await FirebaseAuth.instance.signInWithPopup(googleProvider);
    } else {
      credencial = await FirebaseAuth.instance.signInWithProvider(googleProvider);
    }

    await verificarRolAdmin();

    if (!mounted) return;
    final user = credencial.user;
    Navigator.pushReplacement(
      context,
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 350),
        pageBuilder: (_, __, ___) => DashboardPage(
          nombreUsuario: user?.displayName ?? user?.email ?? 'Usuario',
        ),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
      ),
    );
  } on FirebaseAuthException catch (e) {
    _snack('Error con Google: ${e.message}');
  } finally {
    if (mounted) setState(() => _cargando = false);
  }
}

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.redAccent),
    );
  }

  @override
  void dispose() {
    emailController.dispose();
    passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Background(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(30),
              child: Container(
                width: 420,
                padding: const EdgeInsets.all(35),
                decoration: futuristicBox(context),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(24),
                      child: Image.asset(
                        'assets/logo_maphion.jpeg',
                        width: 120,
                        height: 120,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(height: 25),
                    Text(
                      'MAPHION',
                      style: TextStyle(
                        color: getTextColor(context),
                        fontSize: 38,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 3,
                      ),
                    ),
                    const SizedBox(height: 40),
                    TextField(
                      controller: emailController,
                      style: TextStyle(color: getTextColor(context)),
                      keyboardType: TextInputType.emailAddress,
                      decoration:
                          inputDecoration(context, 'Correo electrónico'),
                    ),
                    const SizedBox(height: 20),
                    TextField(
                      controller: passwordController,
                      obscureText: ocultarPassword,
                      style: TextStyle(color: getTextColor(context)),
                      decoration:
                          inputDecoration(context, 'Contraseña').copyWith(
                        suffixIcon: IconButton(
                          icon: Icon(
                            ocultarPassword
                                ? Icons.visibility_off
                                : Icons.visibility,
                            color: getTextColorSecondary(context),
                          ),
                          onPressed: () => setState(
                              () => ocultarPassword = !ocultarPassword),
                        ),
                      ),
                    ),
                    const SizedBox(height: 35),

                    if (_cargando)
                      const CircularProgressIndicator(
                          color: Color(0xFF4DB6AC))
                    else ...[
                      // ── Botón correo/contraseña ──
                      _botonPrimario('Iniciar sesión', iniciarSesion),
                      const SizedBox(height: 20),

                      // ── Separador ──
                      Row(
                        children: [
                          Expanded(
                              child: Divider(
                                  color: getTextColorSecondary(context)
                                      .withOpacity(0.4))),
                          Padding(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 12),
                            child: Text('O',
                                style: TextStyle(
                                    color: getTextColorSecondary(context),
                                    fontSize: 14)),
                          ),
                          Expanded(
                              child: Divider(
                                  color: getTextColorSecondary(context)
                                      .withOpacity(0.4))),
                        ],
                      ),
                      const SizedBox(height: 20),

                      // ── Botón Google ──
                      SizedBox(
                        width: double.infinity,
                        height: 58,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: Colors.black87,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(18)),
                          ),
                          icon: Image.asset(
                            'assets/logo_google.png',
                            height: 24,
                            errorBuilder: (_, __, ___) => const Icon(
                                Icons.g_mobiledata,
                                color: Colors.redAccent,
                                size: 28),
                          ),
                          label: const Text(
                            'Continuar con Google',
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                          onPressed: _iniciarSesionConGoogle,
                        ),
                      ),
                      const SizedBox(height: 20),

                      // ── Botón crear cuenta ──
                      _botonSecundario('Crear cuenta', () {
                        Navigator.push(
                          context,
                          PageRouteBuilder(
                            transitionDuration:
                                const Duration(milliseconds: 350),
                            pageBuilder: (_, __, ___) =>
                                const RegisterPage(),
                            transitionsBuilder: (_, anim, __, child) {
                              final curved = CurvedAnimation(
                                  parent: anim, curve: Curves.easeInOut);
                              return FadeTransition(
                                opacity: curved,
                                child: SlideTransition(
                                  position: Tween<Offset>(
                                    begin: const Offset(0.05, 0),
                                    end: Offset.zero,
                                  ).animate(curved),
                                  child: child,
                                ),
                              );
                            },
                          ),
                        );
                      }),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  REGISTRO  (usa Firebase Authentication)
// ─────────────────────────────────────────────
class RegisterPage extends StatefulWidget {
  const RegisterPage({super.key});

  @override
  State<RegisterPage> createState() => _RegisterPageState();
}

class _RegisterPageState extends State<RegisterPage> {
  final emailController = TextEditingController();
  final passwordController = TextEditingController();
  final repeatController = TextEditingController();
  bool ocultarPassword = true;
  bool ocultarRepeat = true;
  bool _cargando = false;

  bool _esEmailValido(String email) => RegExp(
        r"^[a-zA-Z0-9.a-zA-Z0-9.!#$%&'*+-/=?^_`{|}~]+@[a-zA-Z0-9]+\.[a-zA-Z]+",
      ).hasMatch(email);

  // ── Crear cuenta en Firebase Auth ──
  Future<void> crearCuenta() async {
    final email = emailController.text.trim();
    final pass = passwordController.text.trim();
    final repeat = repeatController.text.trim();

    if (email.isEmpty || pass.isEmpty || repeat.isEmpty) {
      _snack('Completá todos los campos');
      return;
    }
    if (!_esEmailValido(email)) {
      _snack('Ingresá un formato de correo válido');
      return;
    }
    if (pass.length < 6) {
      _snack('La contraseña debe tener al menos 6 caracteres');
      return;
    }
    if (!pass.contains(RegExp(r'[A-Z]'))) {
      _snack('La contraseña debe tener al menos una letra mayúscula');
      return;
    }
    if (pass != repeat) {
      _snack('Las contraseñas no coinciden');
      return;
    }

    setState(() => _cargando = true);
    try {
      final credencial = await FirebaseAuth.instance
          .createUserWithEmailAndPassword(email: email, password: pass);

      // Se crea el documento del usuario en Firestore con rol básico.
      // El rol 'admin' se asigna manualmente desde la consola de
      // Firebase (o por un admin ya existente), nunca desde la app.
      final uid = credencial.user?.uid;
      if (uid != null) {
        await FirebaseFirestore.instance.collection('usuarios').doc(uid).set({
          'email': email,
          'nombre': email,
          'rol': 'usuario',
          'creadoEn': DateTime.now(),
        });
      }

      // createUserWithEmailAndPassword deja logueado automáticamente al
      // usuario recién creado. Si no recargamos acá, perfilNotifier se
      // queda con los datos de la cuenta anterior (si había una sesión
      // previa en este dispositivo) hasta el próximo login explícito.
      await verificarRolAdmin();

      if (!mounted) return;
      _snack('Cuenta creada correctamente', color: Colors.green);
      Navigator.pop(context);
    } on FirebaseAuthException catch (e) {
      String mensaje = 'Error al crear la cuenta';
      if (e.code == 'email-already-in-use') {
        mensaje = 'Ese correo ya tiene una cuenta registrada';
      } else if (e.code == 'weak-password') {
        mensaje = 'La contraseña es demasiado débil';
      } else if (e.code == 'invalid-email') {
        mensaje = 'El formato del correo no es válido';
      }
      _snack(mensaje);
    } finally {
      if (mounted) setState(() => _cargando = false);
    }
  }

  void _snack(String msg, {Color color = Colors.redAccent}) =>
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(msg, style: const TextStyle(color: Colors.white)),
            backgroundColor: color),
      );

  @override
  void dispose() {
    emailController.dispose();
    passwordController.dispose();
    repeatController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Background(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: Text('Crear cuenta',
              style: TextStyle(color: getTextColor(context))),
          iconTheme: IconThemeData(color: getTextColor(context)),
        ),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(30),
            child: Container(
              width: 420,
              padding: const EdgeInsets.all(35),
              decoration: futuristicBox(context),
              child: Column(
                children: [
                  _campoTexto(context, emailController, 'Correo electrónico',
                      teclado: TextInputType.emailAddress),
                  const SizedBox(height: 20),
                  _campoPassword(
                    context,
                    passwordController,
                    'Contraseña',
                    ocultar: ocultarPassword,
                    toggle: () =>
                        setState(() => ocultarPassword = !ocultarPassword),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      ' * Mínimo 6 caracteres y al menos 1 mayúscula.',
                      style: TextStyle(
                          color: getTextColorSecondary(context), fontSize: 12),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _campoPassword(
                    context,
                    repeatController,
                    'Repetir contraseña',
                    ocultar: ocultarRepeat,
                    toggle: () =>
                        setState(() => ocultarRepeat = !ocultarRepeat),
                  ),
                  const SizedBox(height: 35),
                  if (_cargando)
                    const CircularProgressIndicator(color: Color(0xFF4DB6AC))
                  else
                    _botonPrimario('Crear cuenta', crearCuenta),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  DASHBOARD (navegación principal)
// ─────────────────────────────────────────────
class DashboardPage extends StatefulWidget {
  final String nombreUsuario;
  const DashboardPage({super.key, required this.nombreUsuario});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  int selectedIndex = 0;
  bool _mostrarMapaGPS = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mostrarMensajeBienvenida();
    });
  }

  void _mostrarMensajeBienvenida() {
    bool isDark = Theme.of(context).brightness == Brightness.dark;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return AlertDialog(
          backgroundColor:
              isDark ? const Color(0xFF1E1E2C) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Column(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.asset(
                  'assets/logo_maphion.jpeg',
                  height: 80,
                  errorBuilder: (context, error, stackTrace) {
                    return const Icon(Icons.map,
                        size: 80, color: Color(0xFF4DB6AC));
                  },
                ),
              ),
              const SizedBox(height: 15),
              Text(
                '¡Bienvenido a MAPHION!',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: getTextColor(context),
                  fontWeight: FontWeight.bold,
                  fontSize: 22,
                ),
              ),
            ],
          ),
          content: Text(
            'Aquí podrás tener un control de tu ciudad o registrar algún problema.',
            textAlign: TextAlign.center,
            style: TextStyle(
                color: getTextColorSecondary(context), fontSize: 16),
          ),
          actionsAlignment: MainAxisAlignment.center,
          actions: [
            SizedBox(
              width: 150,
              height: 45,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF4DB6AC),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: () {
                  Navigator.of(context).pop();
                },
                child: const Text(
                  'Aceptar',
                  style: TextStyle(
                    color: Colors.black,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget buildPage() {
    switch (selectedIndex) {
      case 0:
        return const CamaraPage();
      case 1:
        return const SensoresPage();
      case 2:
        return MapaInformacionPage(
          onVerMapaGPS: () {
            setState(() => _mostrarMapaGPS = true);
          },
        );
      case 3:
        return const HistorialPage();
      case 4:
        return PerfilPage(nombre: widget.nombreUsuario);
      default:
        return const CamaraPage();
    }
  }

  Widget _iconoPerfil(DatosPerfil perfil, bool isSelected, double r) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: isSelected
              ? const Color(0xFF4DB6AC)
              : Colors.transparent,
          width: 2,
        ),
      ),
      child: CircleAvatar(
        radius: r,
        backgroundColor: isSelected
            ? const Color(0xFF4DB6AC)
            : getTextColorSecondary(context).withOpacity(0.1),
        backgroundImage: !perfil.usaAvatar && perfil.fotoUrl != null
            ? NetworkImage(perfil.fotoUrl!)
            : null,
        child: perfil.usaAvatar
            ? Icon(
                IconData(perfil.iconoCode, fontFamily: 'MaterialIcons'),
                size: r * 1.5,
                color: isSelected ? Colors.black : Colors.white70,
              )
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool mobile = MediaQuery.of(context).size.width < 850;
    bool isDark = Theme.of(context).brightness == Brightness.dark;

    if (_mostrarMapaGPS && selectedIndex == 2) {
      return Scaffold(
        body: Stack(
          children: [
            const MapaPage(),
            Positioned(
              top: MediaQuery.of(context).padding.top + 10,
              left: 16,
              child: FloatingActionButton.small(
                heroTag: 'volver_info',
                backgroundColor: const Color(0xFF4DB6AC),
                onPressed: () {
                  setState(() => _mostrarMapaGPS = false);
                },
                child: const Icon(Icons.info_outline, color: Colors.black),
              ),
            ),
          ],
        ),
      );
    }

    return AnimatedBuilder(
      animation: Listenable.merge([esAdminNotifier, modoAdminNotifier]),
      builder: (context, _) {
        // "Sensores" solo se muestra a administradores con el modo admin
        // activado (switch en Perfil).
        final bool mostrarSensores =
            esAdminNotifier.value && modoAdminNotifier.value;

        // Índices lógicos (fijos) de las pestañas actualmente visibles, en
        // orden. buildPage() sigue usando esos índices fijos sin cambios.
        final List<int> indicesVisibles = [
          0, // Cámara
          if (mostrarSensores) 1, // Sensores (solo admin)
          2, // Mapa
          3, // Registros
          4, // Perfil
        ];

        // Si la pestaña seleccionada dejó de estar visible (por ejemplo,
        // el admin apagó el modo admin estando en Sensores), volvemos a
        // Cámara automáticamente.
        if (!indicesVisibles.contains(selectedIndex)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() => selectedIndex = 0);
          });
        }
        final int indiceSeguro =
            indicesVisibles.contains(selectedIndex) ? selectedIndex : 0;

        return Scaffold(
          body: mobile
              ? Column(
                  children: [
                    Expanded(child: buildPage()),
                    BottomNavigationBar(
                      currentIndex: indicesVisibles.indexOf(indiceSeguro),
                      backgroundColor:
                          isDark ? const Color(0xFF101623) : Colors.white,
                      selectedItemColor: const Color(0xFF4DB6AC),
                      unselectedItemColor: getTextColorSecondary(context),
                      type: BottomNavigationBarType.fixed,
                      onTap: (v) {
                        setState(() {
                          selectedIndex = indicesVisibles[v];
                          _mostrarMapaGPS = false;
                        });
                      },
                      items: [
                        const BottomNavigationBarItem(
                          icon: Icon(Icons.camera_alt),
                          label: 'Cámara',
                        ),
                        if (mostrarSensores)
                          const BottomNavigationBarItem(
                            icon: Icon(Icons.sensors),
                            label: 'Sensores',
                          ),
                        const BottomNavigationBarItem(
                          icon: Icon(Icons.map),
                          label: 'Mapa',
                        ),
                        const BottomNavigationBarItem(
                          icon: Icon(Icons.list_alt),
                          label: 'Registros',
                        ),
                        BottomNavigationBarItem(
                          icon: ValueListenableBuilder<DatosPerfil>(
                            valueListenable: perfilNotifier,
                            builder: (_, p, __) =>
                                _iconoPerfil(p, false, 12),
                          ),
                          activeIcon: ValueListenableBuilder<DatosPerfil>(
                            valueListenable: perfilNotifier,
                            builder: (_, p, __) =>
                                _iconoPerfil(p, true, 12),
                          ),
                          label: 'Perfil',
                        ),
                      ],
                    ),
                  ],
                )
              : Row(
                  children: [
                    NavigationRail(
                      backgroundColor:
                          isDark ? const Color(0xFF101623) : Colors.white,
                      selectedIndex: indicesVisibles.indexOf(indiceSeguro),
                      onDestinationSelected: (v) {
                        setState(() {
                          selectedIndex = indicesVisibles[v];
                          _mostrarMapaGPS = false;
                        });
                      },
                      labelType: NavigationRailLabelType.all,
                      selectedIconTheme: const IconThemeData(
                          color: Color(0xFF4DB6AC), size: 30),
                      unselectedIconTheme:
                          IconThemeData(color: getTextColorSecondary(context)),
                      destinations: [
                        const NavigationRailDestination(
                          icon: Icon(Icons.camera_alt),
                          label: Text('Cámara'),
                        ),
                        if (mostrarSensores)
                          const NavigationRailDestination(
                            icon: Icon(Icons.sensors),
                            label: Text('Sensores'),
                          ),
                        const NavigationRailDestination(
                          icon: Icon(Icons.map),
                          label: Text('Mapa'),
                        ),
                        const NavigationRailDestination(
                          icon: Icon(Icons.list_alt),
                          label: Text('Registros'),
                        ),
                        NavigationRailDestination(
                          icon: ValueListenableBuilder<DatosPerfil>(
                            valueListenable: perfilNotifier,
                            builder: (_, p, __) =>
                                _iconoPerfil(p, false, 14),
                          ),
                          selectedIcon: ValueListenableBuilder<DatosPerfil>(
                            valueListenable: perfilNotifier,
                            builder: (_, p, __) =>
                                _iconoPerfil(p, true, 14),
                          ),
                          label: const Text('Perfil'),
                        ),
                      ],
                    ),
                    Expanded(child: buildPage()),
                  ],
                ),
        );
      },
    );
  }
}

// ─────────────────────────────────────────────
//  HISTORIAL DE REGISTROS  (lee de Firestore)
// ─────────────────────────────────────────────
class HistorialPage extends StatelessWidget {
  const HistorialPage({super.key});

  String _formatearFecha(DateTime fecha) {
    return '${fecha.day.toString().padLeft(2, '0')}/'
        '${fecha.month.toString().padLeft(2, '0')}/'
        '${fecha.year}  '
        '${fecha.hour.toString().padLeft(2, '0')}:'
        '${fecha.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return Background(
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Center(child: TitleText('Problemas Registrados')),
              const SizedBox(height: 20),
              Expanded(
                child: StreamBuilder<QuerySnapshot>(
                  stream: FirebaseFirestore.instance
                      .collection('reportes')
                      .orderBy('fecha', descending: true)
                      .snapshots(),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Center(
                        child: CircularProgressIndicator(
                            color: Color(0xFF4DB6AC)),
                      );
                    }
                    if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
                      return Center(
                        child: Text(
                          "No se registró ningún problema",
                          style: TextStyle(
                            color: getTextColorSecondary(context),
                            fontSize: 18,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      );
                    }

                    final docs = snapshot.data!.docs;
                    // UID del usuario actualmente logueado
                    final String? uidActual =
                        FirebaseAuth.instance.currentUser?.uid;

                    return ListView.builder(
                      itemCount: docs.length,
                      itemBuilder: (context, index) {
                        final data =
                            docs[index].data() as Map<String, dynamic>;
                        final docId = docs[index].id;
                        final String descripcion =
                            data['descripcion'] ?? 'Sin descripción';
                        final String ubicacion =
                            data['ubicacion'] ?? 'Ubicación no especificada';
                        final String? imagenUrl = data['imagenUrl'];
                        final String? imagenBase64 = data['imagenBase64'];
                        final String? usuarioEmail = data['usuarioEmail'];
                        final String? usuarioId = data['usuarioId'];
                        final Timestamp? fecha = data['fecha'];

                        // El dueño siempre puede editar/eliminar su propio registro.
                        // Un admin con "modo admin" activo puede además ELIMINAR
                        // cualquier registro (no editar los ajenos).
                        final bool esDueno =
                            uidActual != null && uidActual == usuarioId;

                        // Widget de imagen: intenta URL, luego base64, luego placeholder
                        Widget imagenWidget;
                        if (imagenUrl != null && imagenUrl.isNotEmpty) {
                          imagenWidget = ClipRRect(
                            borderRadius: BorderRadius.circular(15),
                            child: Image.network(
                              imagenUrl,
                              height: 200,
                              width: double.infinity,
                              fit: BoxFit.cover,
                              loadingBuilder: (_, child, progress) =>
                                  progress == null
                                      ? child
                                      : const SizedBox(
                                          height: 200,
                                          child: Center(
                                            child: CircularProgressIndicator(
                                                color: Color(0xFF4DB6AC)),
                                          ),
                                        ),
                              errorBuilder: (_, __, ___) {
                                // Si la URL falla, intentamos base64
                                if (imagenBase64 != null &&
                                    imagenBase64.isNotEmpty) {
                                  return ClipRRect(
                                    borderRadius: BorderRadius.circular(15),
                                    child: Image.memory(
                                      base64Decode(imagenBase64),
                                      height: 200,
                                      width: double.infinity,
                                      fit: BoxFit.cover,
                                    ),
                                  );
                                }
                                return Container(
                                  height: 200,
                                  decoration: BoxDecoration(
                                    color: Colors.grey.withOpacity(0.2),
                                    borderRadius: BorderRadius.circular(15),
                                  ),
                                  child: const Center(
                                    child: Icon(Icons.broken_image,
                                        color: Colors.grey, size: 60),
                                  ),
                                );
                              },
                            ),
                          );
                        } else if (imagenBase64 != null &&
                            imagenBase64.isNotEmpty) {
                          // No hay URL pero sí base64
                          imagenWidget = ClipRRect(
                            borderRadius: BorderRadius.circular(15),
                            child: Image.memory(
                              base64Decode(imagenBase64),
                              height: 200,
                              width: double.infinity,
                              fit: BoxFit.cover,
                            ),
                          );
                        } else {
                          imagenWidget = Container(
                            height: 200,
                            decoration: BoxDecoration(
                              color: Colors.grey.withOpacity(0.2),
                              borderRadius: BorderRadius.circular(15),
                            ),
                            child: const Center(
                              child: Icon(Icons.image_not_supported,
                                  color: Colors.grey, size: 60),
                            ),
                          );
                        }

                        return Container(
                          margin: const EdgeInsets.only(bottom: 25),
                          padding: const EdgeInsets.all(15),
                          decoration: futuristicBox(context),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              imagenWidget,

                              const SizedBox(height: 15),
                              Text(
                                descripcion,
                                style: TextStyle(
                                  color: getTextColor(context),
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Icon(Icons.location_on,
                                      color: Color(0xFF4DB6AC), size: 20),
                                  const SizedBox(width: 5),
                                  Expanded(
                                    child: Text(
                                      ubicacion,
                                      style: TextStyle(
                                        color: getTextColorSecondary(context),
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                ],
                              ),

                              // ── Usuario y fecha ──
                              if (usuarioEmail != null || fecha != null) ...[
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    if (usuarioEmail != null) ...[
                                      Icon(Icons.person_outline,
                                          color:
                                              getTextColorSecondary(context),
                                          size: 16),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: Text(
                                          usuarioEmail,
                                          style: TextStyle(
                                              color: getTextColorSecondary(
                                                  context),
                                              fontSize: 12),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                    if (fecha != null) ...[
                                      Icon(Icons.access_time,
                                          color:
                                              getTextColorSecondary(context),
                                          size: 16),
                                      const SizedBox(width: 4),
                                      Text(
                                        _formatearFecha(fecha.toDate()),
                                        style: TextStyle(
                                            color: getTextColorSecondary(
                                                context),
                                            fontSize: 12),
                                      ),
                                    ],
                                  ],
                                ),
                              ],

                              // ── Botones editar/eliminar ──
                              // Editar: solo el dueño.
                              // Eliminar: el dueño, o un admin con "modo admin" activo
                              // (puede eliminar CUALQUIER reporte).
                              AnimatedBuilder(
                                animation: Listenable.merge(
                                    [esAdminNotifier, modoAdminNotifier]),
                                builder: (context, _) {
                                  final bool esAdminActivo =
                                      esAdminNotifier.value &&
                                          modoAdminNotifier.value;
                                  final bool puedeEliminar =
                                      esDueno || esAdminActivo;
                                  // Un admin elimina como tal solo cuando NO es su
                                  // propio reporte (si es el suyo, es simplemente "el dueño").
                                  final bool eliminaComoAdmin =
                                      esAdminActivo && !esDueno;

                                  if (!puedeEliminar) {
                                    return const SizedBox.shrink();
                                  }

                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const SizedBox(height: 20),
                                      if (eliminaComoAdmin) ...[
                                        Row(
                                          children: [
                                            const Icon(Icons.shield_outlined,
                                                color: Colors.orangeAccent,
                                                size: 16),
                                            const SizedBox(width: 4),
                                            Text(
                                              'Reporte de otro usuario',
                                              style: TextStyle(
                                                color: Colors.orangeAccent,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 10),
                                      ],
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.end,
                                        children: [
                                          if (esDueno) ...[
                                            OutlinedButton.icon(
                                              style: OutlinedButton.styleFrom(
                                                side: const BorderSide(
                                                    color: Color(0xFF4DB6AC)),
                                                shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          12),
                                                ),
                                              ),
                                              onPressed: () {
                                                Navigator.push(
                                                  context,
                                                  MaterialPageRoute(
                                                    builder: (_) =>
                                                        EditarReportePage(
                                                      docId: docId,
                                                      descripcionActual:
                                                          descripcion,
                                                      imagenUrlActual:
                                                          imagenUrl,
                                                    ),
                                                  ),
                                                );
                                              },
                                              icon: const Icon(
                                                  Icons.edit_outlined,
                                                  color: Color(0xFF4DB6AC),
                                                  size: 20),
                                              label: const Text(
                                                "Editar",
                                                style: TextStyle(
                                                    color: Color(0xFF4DB6AC),
                                                    fontWeight:
                                                        FontWeight.bold),
                                              ),
                                            ),
                                            const SizedBox(width: 12),
                                          ],
                                          ElevatedButton.icon(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: Colors
                                                  .redAccent
                                                  .withOpacity(0.9),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                              ),
                                            ),
                                            onPressed: () async {
                                              // Si es un admin eliminando el reporte
                                              // de OTRO usuario, pedimos confirmación
                                              // extra para evitar borrados accidentales.
                                              if (eliminaComoAdmin) {
                                                final bool? confirmar =
                                                    await showDialog<bool>(
                                                  context: context,
                                                  builder: (ctx) => AlertDialog(
                                                    title: const Text(
                                                        'Eliminar reporte ajeno'),
                                                    content: Text(
                                                        'Estás por eliminar un reporte que no subiste vos'
                                                        '${usuarioEmail != null ? ' (de $usuarioEmail)' : ''}.'
                                                        ' Esta acción no se puede deshacer. ¿Confirmás?'),
                                                    actions: [
                                                      TextButton(
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                                ctx, false),
                                                        child: const Text(
                                                            'Cancelar'),
                                                      ),
                                                      ElevatedButton(
                                                        style: ElevatedButton
                                                            .styleFrom(
                                                          backgroundColor:
                                                              Colors
                                                                  .redAccent,
                                                        ),
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                                ctx, true),
                                                        child: const Text(
                                                            'Eliminar'),
                                                      ),
                                                    ],
                                                  ),
                                                );
                                                if (confirmar != true) return;
                                              }

                                              // Borramos primero la imagen en Storage (si existe)
                                              // para no dejar archivos huérfanos facturables.
                                              if (imagenUrl != null &&
                                                  imagenUrl.isNotEmpty) {
                                                try {
                                                  await FirebaseStorage
                                                      .instance
                                                      .refFromURL(imagenUrl)
                                                      .delete();
                                                } on FirebaseException catch (e) {
                                                  // No bloqueamos el borrado del reporte,
                                                  // pero mostramos el error real (antes
                                                  // quedaba oculto y parecía que "no pasaba nada").
                                                  debugPrint(
                                                      'Error Storage delete → code: ${e.code} | message: ${e.message}');
                                                  if (context.mounted) {
                                                    ScaffoldMessenger.of(
                                                            context)
                                                        .showSnackBar(
                                                      SnackBar(
                                                        content: Text(
                                                            'Aviso: no se pudo borrar la imagen anterior (${e.code}). El registro se elimina igual.'),
                                                        backgroundColor:
                                                            Colors.orange,
                                                      ),
                                                    );
                                                  }
                                                } catch (e) {
                                                  debugPrint(
                                                      'Error inesperado al borrar imagen: $e');
                                                }
                                              }

                                              await FirebaseFirestore.instance
                                                  .collection('reportes')
                                                  .doc(docId)
                                                  .delete();
                                              if (context.mounted) {
                                                ScaffoldMessenger.of(context)
                                                    .showSnackBar(
                                                  SnackBar(
                                                    content: Text(
                                                        eliminaComoAdmin
                                                            ? 'Reporte eliminado por administrador'
                                                            : 'Registro eliminado exitosamente'),
                                                    backgroundColor:
                                                        Colors.redAccent,
                                                  ),
                                                );
                                              }
                                            },
                                            icon: const Icon(
                                                Icons.delete_outline,
                                                color: Colors.white,
                                                size: 20),
                                            label: const Text(
                                              "Eliminar registro",
                                              style: TextStyle(
                                                  color: Colors.white,
                                                  fontWeight:
                                                      FontWeight.bold),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  EDITAR REPORTE  (descripción + foto)
// ─────────────────────────────────────────────
class EditarReportePage extends StatefulWidget {
  final String docId;
  final String descripcionActual;
  final String? imagenUrlActual;

  const EditarReportePage({
    super.key,
    required this.docId,
    required this.descripcionActual,
    this.imagenUrlActual,
  });

  @override
  State<EditarReportePage> createState() => _EditarReportePageState();
}

class _EditarReportePageState extends State<EditarReportePage> {
  late final TextEditingController _descripcionController;
  final ImagePicker _picker = ImagePicker();

  Uint8List? _imageBytesNuevos; // null = el usuario no cambió la foto
  bool _guardando = false;

  @override
  void initState() {
    super.initState();
    _descripcionController =
        TextEditingController(text: widget.descripcionActual);
  }

  @override
  void dispose() {
    _descripcionController.dispose();
    super.dispose();
  }

  void _snackError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.redAccent),
    );
  }

  void _mostrarOpcionesImagen() {
    bool isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet(
      context: context,
      backgroundColor: isDark ? const Color(0xFF101623) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => Padding(
        padding: const EdgeInsets.all(25),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Cambiar foto',
              style: TextStyle(
                  color: getTextColor(context),
                  fontSize: 22,
                  fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 20),
            ListTile(
              leading: const Icon(Icons.camera_alt, color: Color(0xFF4DB6AC)),
              title: Text('Sacar una foto',
                  style: TextStyle(color: getTextColor(context))),
              onTap: () {
                Navigator.pop(context);
                _obtenerImagen(ImageSource.camera);
              },
            ),
            ListTile(
              leading:
                  const Icon(Icons.photo_library, color: Color(0xFF4DB6AC)),
              title: Text('Buscar de la galería',
                  style: TextStyle(color: getTextColor(context))),
              onTap: () {
                Navigator.pop(context);
                _obtenerImagen(ImageSource.gallery);
              },
            ),
            const SizedBox(height: 15),
          ],
        ),
      ),
    );
  }

  Future<void> _obtenerImagen(ImageSource fuente) async {
    try {
      final XFile? foto = await _picker.pickImage(
        source: fuente,
        imageQuality: 85,
      );
      if (foto != null) {
        final bytes = await foto.readAsBytes();
        setState(() => _imageBytesNuevos = bytes);
      }
    } catch (e) {
      _snackError('Error al seleccionar imagen: $e');
    }
  }

  Future<void> _guardarCambios() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      _snackError('Tu sesión expiró. Volvé a iniciar sesión.');
      return;
    }

    String descr = _descripcionController.text.trim();
    if (descr.isEmpty) descr = 'Sin descripción';

    setState(() => _guardando = true);

    try {
      final Map<String, dynamic> datosActualizados = {
        'descripcion': descr,
        'fechaEdicion': FieldValue.serverTimestamp(),
      };

// Si el usuario eligió una foto nueva, la subimos a Storage
if (_imageBytesNuevos != null) {
  // Nombre FIJO por reporte (docId + uid) → sobrescribe siempre el mismo
  // archivo Y cumple las reglas de Storage (que exigen "..._{uid}.jpg"
  // para autorizar update/delete).
  final String nombreArchivo = 'reportes/${widget.docId}_${user.uid}.jpg';
  final Reference ref =
      FirebaseStorage.instance.ref().child(nombreArchivo);
  final UploadTask uploadTask = ref.putData(
    _imageBytesNuevos!,
    SettableMetadata(contentType: 'image/jpeg'),
  );
  final TaskSnapshot snapshot = await uploadTask;
  final String nuevaUrl = await snapshot.ref.getDownloadURL();
  datosActualizados['imagenUrl'] = nuevaUrl;

  // Si la foto anterior estaba guardada con OTRO nombre (por ejemplo la
  // del esquema viejo "timestamp_uid.jpg" usado al crear el reporte),
  // la borramos para no dejarla huérfana. Si ya era el mismo archivo
  // (ediciones siguientes), no hace falta borrar nada: putData ya lo
  // sobrescribió.
  final String? urlAnterior = widget.imagenUrlActual;
  if (urlAnterior != null && urlAnterior.isNotEmpty) {
    try {
      final Reference refAnterior =
          FirebaseStorage.instance.refFromURL(urlAnterior);
      if (refAnterior.fullPath != ref.fullPath) {
        await refAnterior.delete();
      }
    } on FirebaseException catch (e) {
      debugPrint(
          'Error Storage delete (edición) → code: ${e.code} | message: ${e.message}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
                'Aviso: no se pudo borrar la imagen anterior (${e.code}).'),
            backgroundColor: Colors.orange,
          ),
        );
      }
    } catch (e) {
      debugPrint('Error inesperado al borrar imagen anterior: $e');
    }
  }
}

      await FirebaseFirestore.instance
          .collection('reportes')
          .doc(widget.docId)
          .update(datosActualizados);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Registro actualizado correctamente'),
          backgroundColor: Color(0xFF4DB6AC),
        ),
      );
      Navigator.pop(context);
    } catch (e) {
      debugPrint('Error al actualizar el registro: $e');
      _snackError('No se pudo actualizar el registro. Intentá de nuevo.');
    } finally {
      if (mounted) setState(() => _guardando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Background(
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Row(
                children: [
                  IconButton(
                    icon:
                        Icon(Icons.arrow_back, color: getTextColor(context)),
                    onPressed: () => Navigator.pop(context),
                  ),
                  Expanded(
                    child: Center(
                      child: TitleText('Editar registro'),
                    ),
                  ),
                  const SizedBox(width: 48), // balancea el IconButton
                ],
              ),
              const SizedBox(height: 10),
              GestureDetector(
                onTap: _mostrarOpcionesImagen,
                child: Container(
                  width: double.infinity,
                  height: 250,
                  decoration: futuristicBox(context),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(28),
                    child: _imageBytesNuevos != null
                        ? Image.memory(
                            _imageBytesNuevos!,
                            fit: BoxFit.cover,
                            width: double.infinity,
                            height: double.infinity,
                          )
                        : (widget.imagenUrlActual != null &&
                                widget.imagenUrlActual!.isNotEmpty
                            ? Image.network(
                                widget.imagenUrlActual!,
                                fit: BoxFit.cover,
                                width: double.infinity,
                                height: double.infinity,
                                errorBuilder: (_, __, ___) => const Center(
                                  child: Icon(Icons.broken_image,
                                      color: Colors.grey, size: 60),
                                ),
                              )
                            : const Center(
                                child: Icon(
                                  Icons.camera_alt_outlined,
                                  size: 80,
                                  color: Color(0xFF4DB6AC),
                                ),
                              )),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Tocá la imagen para cambiarla',
                style: TextStyle(
                    color: getTextColorSecondary(context), fontSize: 13),
              ),
              const SizedBox(height: 30),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Descripción',
                  style:
                      TextStyle(color: getTextColor(context), fontSize: 16),
                ),
              ),
              const SizedBox(height: 15),
              TextField(
                controller: _descripcionController,
                style: TextStyle(color: getTextColor(context)),
                decoration: inputDecoration(context, 'Descripción...'),
                maxLines: 3,
              ),
              const SizedBox(height: 40),
              _guardando
                  ? const CircularProgressIndicator(color: Color(0xFF4DB6AC))
                  : _botonPrimario('Guardar cambios', _guardarCambios),
              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  CÁMARA  (guarda en Firestore al subir)
// ─────────────────────────────────────────────
class CamaraPage extends StatefulWidget {
  const CamaraPage({super.key});

  @override
  State<CamaraPage> createState() => _CamaraPageState();
}

class _CamaraPageState extends State<CamaraPage>
    with SingleTickerProviderStateMixin {
  final descripcionController = TextEditingController();
  XFile? _imagenSeleccionada;         // ← referencia al archivo
  Uint8List? _imageBytes;             // ← bytes para preview y subida
  final ImagePicker _picker = ImagePicker();

  LatLng? _ubicacionGPS;
  LatLng? _ubicacionManual;
  bool _cargandoGPS = false;
  bool _subiendoRegistro = false;

  void _mostrarOpcionesImagen() {
    bool isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet(
      context: context,
      backgroundColor: isDark ? const Color(0xFF101623) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => Padding(
        padding: const EdgeInsets.all(25),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Añadir una foto',
              style: TextStyle(
                  color: getTextColor(context),
                  fontSize: 22,
                  fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 20),
            ListTile(
              leading: const Icon(Icons.camera_alt, color: Color(0xFF4DB6AC)),
              title: Text('Sacar una foto',
                  style: TextStyle(color: getTextColor(context))),
              onTap: () {
                Navigator.pop(context);
                _obtenerImagen(ImageSource.camera);
              },
            ),
            ListTile(
              leading:
                  const Icon(Icons.photo_library, color: Color(0xFF4DB6AC)),
              title: Text('Buscar de la galería',
                  style: TextStyle(color: getTextColor(context))),
              onTap: () {
                Navigator.pop(context);
                _obtenerImagen(ImageSource.gallery);
              },
            ),
            const SizedBox(height: 15),
          ],
        ),
      ),
    );
  }

  Future<void> _obtenerImagen(ImageSource fuente) async {
    try {
      final XFile? foto = await _picker.pickImage(
        source: fuente,
        imageQuality: 85,
      );
      if (foto != null) {
        final bytes = await foto.readAsBytes(); // ← leemos como bytes
        setState(() {
          _imagenSeleccionada = foto;
          _imageBytes = bytes;
        });
      }
    } catch (e) {
      _snackError('Error al seleccionar imagen: \$e');
    }
  }

  Future<void> _obtenerGPS() async {
    setState(() => _cargandoGPS = true);
    try {
      final servicioActivo = await Geolocator.isLocationServiceEnabled();
      if (!servicioActivo) {
        _snackError('Activá el GPS en la configuración del dispositivo');
        setState(() => _cargandoGPS = false);
        return;
      }
      LocationPermission permiso = await Geolocator.checkPermission();
      if (permiso == LocationPermission.denied) {
        permiso = await Geolocator.requestPermission();
      }
      if (permiso == LocationPermission.denied ||
          permiso == LocationPermission.deniedForever) {
        _snackError('Permiso de ubicación denegado');
        setState(() => _cargandoGPS = false);
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 15),
      );
      setState(() {
        _ubicacionGPS = LatLng(pos.latitude, pos.longitude);
        _ubicacionManual = null;
        _cargandoGPS = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '📍 Ubicación obtenida: ${pos.latitude.toStringAsFixed(5)}, ${pos.longitude.toStringAsFixed(5)}',
          ),
          backgroundColor: const Color(0xFF4DB6AC),
        ),
      );
    } catch (e) {
      setState(() => _cargandoGPS = false);
      _snackError('No se pudo obtener la ubicación');
    }
  }

  Future<void> _elegirUbicacionManual() async {
    LatLng inicial =
        _ubicacionGPS ?? _ubicacionManual ?? const LatLng(-34.6037, -58.3816);

    if (_ubicacionGPS == null && _ubicacionManual == null) {
      try {
        bool servicioActivo = await Geolocator.isLocationServiceEnabled();
        if (servicioActivo) {
          LocationPermission permiso = await Geolocator.checkPermission();
          if (permiso == LocationPermission.denied) {
            permiso = await Geolocator.requestPermission();
          }
          if (permiso == LocationPermission.whileInUse ||
              permiso == LocationPermission.always) {
            Position pos = await Geolocator.getCurrentPosition(
              desiredAccuracy: LocationAccuracy.medium,
              timeLimit: const Duration(seconds: 4),
            );
            inicial = LatLng(pos.latitude, pos.longitude);
          }
        }
      } catch (_) {}
    }

    if (!mounted) return;
    final resultado = await Navigator.push<LatLng>(
      context,
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 350),
        pageBuilder: (_, __, ___) =>
            _MapaSeleccionPage(posicionInicial: inicial),
        transitionsBuilder: (_, anim, __, child) {
          final curved =
              CurvedAnimation(parent: anim, curve: Curves.easeInOut);
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.08),
                end: Offset.zero,
              ).animate(curved),
              child: child,
            ),
          );
        },
      ),
    );

    if (resultado != null) {
      setState(() {
        _ubicacionManual = resultado;
        _ubicacionGPS = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '📌 Ubicación elegida: ${resultado.latitude.toStringAsFixed(5)}, ${resultado.longitude.toStringAsFixed(5)}',
          ),
          backgroundColor: const Color(0xFF4DB6AC),
        ),
      );
    }
  }

  LatLng? get _ubicacionFinal => _ubicacionGPS ?? _ubicacionManual;

  // ── Subir registro: sube foto a Storage, guarda localmente + en Firestore ──
  Future<void> _subirRegistro() async { if (_imagenSeleccionada == null || _imageBytes == null) {
    _snackError('Por favor, elegí una foto del problema antes de subir el registro.');
    return;
  }

  // ── BUG 2 FIX: verificar usuario ANTES de empezar ──
  final user = FirebaseAuth.instance.currentUser;
  if (user == null) {
    _snackError('Tu sesión expiró. Volvé a iniciar sesión.');
    return;
  }

  String descr = descripcionController.text.trim();
  if (descr.isEmpty) descr = 'Sin descripción';

  String ubiStr = 'Ubicación no especificada';
  if (_ubicacionFinal != null) {
    ubiStr =
        'Lat: ${_ubicacionFinal!.latitude.toStringAsFixed(5)}, Lng: ${_ubicacionFinal!.longitude.toStringAsFixed(5)}';
  }

  setState(() => _subiendoRegistro = true);

  // ── BUG 3 FIX: envolver TODO en un único try-catch ──
  try {
    // 1) Subir imagen a Firebase Storage
    String? storageUrl;
    try {
      final String nombreArchivo =
          'reportes/${DateTime.now().millisecondsSinceEpoch}_${user.uid}.jpg';
      final Reference ref =
          FirebaseStorage.instance.ref().child(nombreArchivo);
       final UploadTask uploadTask = ref.putData(
       _imageBytes!,
       SettableMetadata(contentType: 'image/jpeg'),
       );
final TaskSnapshot snapshot = await uploadTask;
storageUrl = await snapshot.ref.getDownloadURL();
      debugPrint('Imagen subida a Storage: $storageUrl');
    } catch (e) {
      debugPrint('Error al subir imagen a Storage: $e');
      // storageUrl queda null; Firestore se guarda igual sin la URL
    }

    // 2) Guardar en Firestore
    // ── BUG 1 FIX: ELIMINAR imagenBase64 (supera el límite de 1MB) ──
    await FirebaseFirestore.instance.collection('reportes').add({
      'descripcion': descr,
      'ubicacion': ubiStr,
      'latitud': _ubicacionFinal?.latitude,
      'longitud': _ubicacionFinal?.longitude,
      'imagenUrl': storageUrl,
      'fecha': FieldValue.serverTimestamp(),
      'usuarioId': user.uid,     // ya no puede ser null
      'usuarioEmail': user.email,
    });

    // 3) Guardar local (solo si Firestore tuvo éxito)
    final nuevoProblema = RegistroProblema(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      imageBytes: _imageBytes!,
      descripcion: descr,
      ubicacion: ubiStr,
      storageUrl: storageUrl,
    );
    registrosNotifier.value = [...registrosNotifier.value, nuevoProblema];

    // ── BUG 3 FIX: mostrar éxito SOLO si llegamos hasta aquí ──
    if (!mounted) return;
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black87,
      builder: (_) => _DialogExito(isDark: isDark),
    ).then((_) {
      setState(() {
        _imagenSeleccionada = null;
        _imageBytes = null;
        _ubicacionGPS = null;
        _ubicacionManual = null;
        descripcionController.clear();
      });
    });

  } catch (e) {
    // Ahora SÍ le avisamos al usuario cuando algo falla
    debugPrint('Error al guardar el registro: $e');
    if (mounted) {
      _snackError('No se pudo guardar el registro. Revisá tu conexión e intentá de nuevo.');
    }
  } finally {
    if (mounted) setState(() => _subiendoRegistro = false);
  }}

  void _snackError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.redAccent),
    );
  }

  @override
  Widget build(BuildContext context) {
    final LatLng? ubic = _ubicacionFinal;

    return Background(
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const TitleText('Cámara'),
              const SizedBox(height: 10),
              Text(
                '¿Desea registrar alguna incomodidad en su ciudad?',
                style: TextStyle(
                    color: getTextColorSecondary(context), fontSize: 16),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 30),
              GestureDetector(
                onTap: _mostrarOpcionesImagen,
                child: Container(
                  width: double.infinity,
                  height: 250,
                  decoration: futuristicBox(context),
                  child: Center(
                    child: _imageBytes != null
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(28),
                            child: Image.memory( // ← web + mobile compatible
                              _imageBytes!,
                              fit: BoxFit.cover,
                              width: double.infinity,
                              height: double.infinity,
                            ),
                          )
                        : const Icon(
                            Icons.camera_alt_outlined,
                            size: 80,
                            color: Color(0xFF4DB6AC),
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 30),
              Text(
                '¿Quiere agregar alguna descripción?',
                style: TextStyle(color: getTextColor(context), fontSize: 16),
              ),
              const SizedBox(height: 15),
              TextField(
                controller: descripcionController,
                style: TextStyle(color: getTextColor(context)),
                decoration: inputDecoration(context, 'Descripción...'),
                maxLines: 3,
              ),
              const SizedBox(height: 30),
              Text(
                '¿Dónde se encuentra el problema?',
                style: TextStyle(color: getTextColor(context), fontSize: 16),
              ),
              const SizedBox(height: 20),

              _cargandoGPS
                  ? Container(
                      width: 220,
                      height: 50,
                      decoration: BoxDecoration(
                        color: const Color(0xFF4DB6AC),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: const Center(
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(
                            color: Colors.black,
                            strokeWidth: 2.5,
                          ),
                        ),
                      ),
                    )
                  : _botonIcono(
                      _ubicacionGPS != null
                          ? Icons.gps_fixed
                          : Icons.my_location,
                      _ubicacionGPS != null ? 'GPS obtenido ✓' : 'GPS',
                      _obtenerGPS,
                    ),

              const SizedBox(height: 15),
              Text('o sino..',
                  style: TextStyle(
                      color: getTextColorSecondary(context), fontSize: 16)),
              const SizedBox(height: 15),

              _botonIcono(
                _ubicacionManual != null
                    ? Icons.edit_location_alt
                    : Icons.location_on,
                _ubicacionManual != null
                    ? 'Ubicación elegida ✓'
                    : 'Elegir ubicación',
                _elegirUbicacionManual,
              ),

              if (ubic != null) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF4DB6AC).withOpacity(0.12),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: const Color(0xFF4DB6AC).withOpacity(0.4)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _ubicacionGPS != null
                            ? Icons.gps_fixed
                            : Icons.location_pin,
                        color: const Color(0xFF4DB6AC),
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${ubic.latitude.toStringAsFixed(5)}, ${ubic.longitude.toStringAsFixed(5)}',
                        style: const TextStyle(
                          color: Color(0xFF4DB6AC),
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 40),
              _subiendoRegistro
                  ? const CircularProgressIndicator(color: Color(0xFF4DB6AC))
                  : _botonPrimario('Subir registro', _subirRegistro),
              const SizedBox(height: 30),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  MAPA DE SELECCIÓN MANUAL
// ─────────────────────────────────────────────
class _MapaSeleccionPage extends StatefulWidget {
  final LatLng posicionInicial;
  const _MapaSeleccionPage({required this.posicionInicial});

  @override
  State<_MapaSeleccionPage> createState() => _MapaSeleccionPageState();
}

class _MapaSeleccionPageState extends State<_MapaSeleccionPage> {
  late LatLng _seleccion;
  final MapController _mapCtrl = MapController();

  @override
  void initState() {
    super.initState();
    _seleccion = widget.posicionInicial;
  }

  @override
  Widget build(BuildContext context) {
    bool isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapCtrl,
            options: MapOptions(
              initialCenter: widget.posicionInicial,
              initialZoom: 15,
              onTap: (_, latlng) => setState(() => _seleccion = latlng),
            ),
            children: [
              TileLayer(
                urlTemplate:
                    'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.maphion.app',
              ),
              MarkerLayer(
                markers: [
                  Marker(
                    point: _seleccion,
                    width: 60,
                    height: 60,
                    child: const Icon(
                      Icons.location_pin,
                      color: Colors.redAccent,
                      size: 52,
                      shadows: [
                        Shadow(color: Colors.black38, blurRadius: 8)
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Container(
              padding: EdgeInsets.only(
                top: MediaQuery.of(context).padding.top + 10,
                bottom: 12,
                left: 16,
                right: 16,
              ),
              decoration: BoxDecoration(
                color: (isDark ? const Color(0xFF0B1020) : Colors.white)
                    .withOpacity(0.92),
              ),
              child: Row(
                children: [
                  IconButton(
                    icon: Icon(Icons.arrow_back,
                        color: getTextColor(context)),
                    onPressed: () => Navigator.pop(context),
                  ),
                  Expanded(
                    child: Text(
                      'Tocá el mapa para elegir la ubicación',
                      style: TextStyle(
                          color: getTextColor(context),
                          fontSize: 15,
                          fontWeight: FontWeight.w600),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(width: 48),
                ],
              ),
            ),
          ),
          Positioned(
            bottom: 24,
            left: 16,
            right: 16,
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: (isDark ? const Color(0xFF0B1020) : Colors.white)
                        .withOpacity(0.88),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: isDark
                            ? Colors.white12
                            : Colors.grey.shade300),
                  ),
                  child: Text(
                    '📌  ${_seleccion.latitude.toStringAsFixed(6)},  ${_seleccion.longitude.toStringAsFixed(6)}',
                    style: TextStyle(
                        color: getTextColorSecondary(context),
                        fontSize: 13),
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF4DB6AC),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18)),
                    ),
                    onPressed: () =>
                        Navigator.pop(context, _seleccion),
                    icon: const Icon(Icons.check_circle_outline,
                        color: Colors.black),
                    label: const Text(
                      'Confirmar ubicación',
                      style: TextStyle(
                          color: Colors.black,
                          fontSize: 17,
                          fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  DIÁLOGO DE ÉXITO (ANIMACIÓN)
// ─────────────────────────────────────────────
class _DialogExito extends StatefulWidget {
  final bool isDark;
  const _DialogExito({required this.isDark});

  @override
  State<_DialogExito> createState() => _DialogExitoState();
}

class _DialogExitoState extends State<_DialogExito>
    with TickerProviderStateMixin {
  late AnimationController _circuloCtrl;
  late AnimationController _checkCtrl;
  late AnimationController _textoCtrl;
  late AnimationController _confettiCtrl;

  late Animation<double> _circuloScale;
  late Animation<double> _checkDraw;
  late Animation<double> _textoFade;
  late Animation<double> _textoSlide;
  late Animation<double> _confettiFade;

  final List<_ConfettiParticle> _particles = [];

  @override
  void initState() {
    super.initState();

    for (int i = 0; i < 28; i++) {
      _particles.add(_ConfettiParticle.random(i));
    }

    _circuloCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 500));
    _checkCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 500));
    _textoCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 400));
    _confettiCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1200));

    _circuloScale =
        CurvedAnimation(parent: _circuloCtrl, curve: Curves.elasticOut);
    _checkDraw =
        CurvedAnimation(parent: _checkCtrl, curve: Curves.easeOut);
    _textoFade =
        CurvedAnimation(parent: _textoCtrl, curve: Curves.easeIn);
    _textoSlide = Tween<double>(begin: 18, end: 0).animate(
        CurvedAnimation(parent: _textoCtrl, curve: Curves.easeOut));
    _confettiFade =
        CurvedAnimation(parent: _confettiCtrl, curve: Curves.easeOut);

    _circuloCtrl.forward().then((_) {
      _checkCtrl.forward().then((_) {
        _textoCtrl.forward();
        _confettiCtrl.forward();
      });
    });

    Future.delayed(const Duration(milliseconds: 2800), () {
      if (mounted) Navigator.of(context).pop();
    });
  }

  @override
  void dispose() {
    _circuloCtrl.dispose();
    _checkCtrl.dispose();
    _textoCtrl.dispose();
    _confettiCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: AnimatedBuilder(
        animation: Listenable.merge(
            [_circuloCtrl, _checkCtrl, _textoCtrl, _confettiCtrl]),
        builder: (_, __) {
          return Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              ..._particles.map((p) => _buildParticula(p)),
              Container(
                width: 300,
                padding: const EdgeInsets.symmetric(
                    horizontal: 30, vertical: 40),
                decoration: BoxDecoration(
                  color: widget.isDark
                      ? const Color(0xFF1E1E2C)
                      : Colors.white,
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: [
                    BoxShadow(
                      color:
                          const Color(0xFF4DB6AC).withOpacity(0.3),
                      blurRadius: 40,
                      spreadRadius: 4,
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Transform.scale(
                      scale: _circuloScale.value,
                      child: Container(
                        width: 100,
                        height: 100,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: const Color(0xFF4DB6AC),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF4DB6AC)
                                  .withOpacity(0.5),
                              blurRadius: 30,
                              spreadRadius: 4,
                            ),
                          ],
                        ),
                        child: CustomPaint(
                          painter: _CheckPainter(_checkDraw.value),
                        ),
                      ),
                    ),
                    const SizedBox(height: 28),
                    Transform.translate(
                      offset: Offset(0, _textoSlide.value),
                      child: Opacity(
                        opacity: _textoFade.value,
                        child: Column(
                          children: [
                            Text(
                              '¡Registro enviado!',
                              style: TextStyle(
                                color: widget.isDark
                                    ? Colors.white
                                    : Colors.black87,
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                              ),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Tu reporte fue recibido con éxito.\nGracias por mejorar tu ciudad.',
                              style: TextStyle(
                                color: widget.isDark
                                    ? Colors.white60
                                    : Colors.black54,
                                fontSize: 14,
                                height: 1.5,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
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
    );
  }

  Widget _buildParticula(_ConfettiParticle p) {
    final progress = _confettiFade.value;
    if (progress == 0) return const SizedBox.shrink();

    final dy = p.velocityY * progress * 140;
    final dx = p.velocityX * progress * 80;
    final opacity = (1.0 - progress * 0.8).clamp(0.0, 1.0);

    return Positioned(
      left: 150 + dx,
      top: 80 + dy,
      child: Opacity(
        opacity: opacity,
        child: Transform.rotate(
          angle: p.rotation * progress * 6,
          child: Container(
            width: p.size,
            height: p.size * (p.esCirculo ? 1 : 2),
            decoration: BoxDecoration(
              color: p.color,
              borderRadius:
                  BorderRadius.circular(p.esCirculo ? 99 : 3),
            ),
          ),
        ),
      ),
    );
  }
}

class _CheckPainter extends CustomPainter {
  final double progress;
  _CheckPainter(this.progress);

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final paint = Paint()
      ..color = Colors.black
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final cx = size.width / 2;
    final cy = size.height / 2;

    final p1 = Offset(cx - 22, cy);
    final p2 = Offset(cx - 5, cy + 16);
    final p3 = Offset(cx + 22, cy - 18);

    final totalLen = (p2 - p1).distance + (p3 - p2).distance;
    final drawn = progress * totalLen;
    final seg1 = (p2 - p1).distance;

    if (drawn <= seg1) {
      final t = drawn / seg1;
      canvas.drawLine(p1, Offset.lerp(p1, p2, t)!, paint);
    } else {
      canvas.drawLine(p1, p2, paint);
      final t = (drawn - seg1) / (p3 - p2).distance;
      canvas.drawLine(p2, Offset.lerp(p2, p3, t.clamp(0, 1))!, paint);
    }
  }

  @override
  bool shouldRepaint(_CheckPainter old) => old.progress != progress;
}

class _ConfettiParticle {
  final double velocityX;
  final double velocityY;
  final double rotation;
  final double size;
  final Color color;
  final bool esCirculo;

  _ConfettiParticle({
    required this.velocityX,
    required this.velocityY,
    required this.rotation,
    required this.size,
    required this.color,
    required this.esCirculo,
  });

  static final List<Color> _colores = [
    const Color(0xFF4DB6AC),
    const Color(0xFF00E5FF),
    Colors.greenAccent,
    Colors.amberAccent,
    Colors.pinkAccent,
    Colors.purpleAccent,
    Colors.white,
  ];

  factory _ConfettiParticle.random(int seed) {
    final r = seed * 1.618033;
    return _ConfettiParticle(
      velocityX: ((seed % 7) - 3.0) * 2.2,
      velocityY: -((seed % 5) + 2.0) * 1.6,
      rotation: r,
      size: 6.0 + (seed % 6) * 1.5,
      color: _colores[seed % _colores.length],
      esCirculo: seed % 3 == 0,
    );
  }
}

// ─────────────────────────────────────────────
//  SENSORES
// ─────────────────────────────────────────────
class SensoresPage extends StatelessWidget {
  const SensoresPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Background(
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: ListView(
            children: [
              const TitleText('Sensores del dispositivo'),
              const SizedBox(height: 30),
              SensorButton(
                title: 'Luxómetro',
                icon: Icons.light_mode,
                onTap: () => Navigator.push(
                  context,
                  PageRouteBuilder(
                    transitionDuration: const Duration(milliseconds: 350),
                    pageBuilder: (_, __, ___) => const LuxometroPage(),
                    transitionsBuilder: (_, anim, __, child) {
                      final curved = CurvedAnimation(
                          parent: anim, curve: Curves.easeInOut);
                      return FadeTransition(
                        opacity: curved,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0.05, 0),
                            end: Offset.zero,
                          ).animate(curved),
                          child: child,
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 20),
              SensorButton(
                title: 'Detector de Pozos',
                icon: Icons.speed,
                onTap: () => Navigator.push(
                  context,
                  PageRouteBuilder(
                    transitionDuration: const Duration(milliseconds: 350),
                    pageBuilder: (_, __, ___) => const AcelerometroPage(),
                    transitionsBuilder: (_, anim, __, child) {
                      final curved = CurvedAnimation(
                          parent: anim, curve: Curves.easeInOut);
                      return FadeTransition(
                        opacity: curved,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0.05, 0),
                            end: Offset.zero,
                          ).animate(curved),
                          child: child,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class LuxometroPage extends StatefulWidget {
  const LuxometroPage({super.key});

  @override
  State<LuxometroPage> createState() => _LuxometroPageState();
}

class _LuxometroPageState extends State<LuxometroPage> {
  String lux = '0';
  String estado = 'Iniciando...';
  StreamSubscription? _luxSub;
  DateTime? _ultimoGuardado;

  @override
  void initState() {
    super.initState();
    _iniciar();
  }

  @override
  void dispose() {
    _luxSub?.cancel();
    super.dispose();
  }

  void _iniciar() {
    try {
      _luxSub = Light().lightSensorStream.listen((valor) {
        if (!mounted) return;
        final n = int.tryParse(valor.toString()) ?? 0;
        setState(() {
          lux = valor.toString();
          estado = n < 50
              ? 'Muy oscuro'
              : n < 200
                  ? 'Poca luz'
                  : n < 1000
                      ? 'Luz normal'
                      : 'Muy iluminado';
        });

        final ahora = DateTime.now();
        if (_ultimoGuardado == null ||
            ahora.difference(_ultimoGuardado!).inSeconds >= 5) {
          _ultimoGuardado = ahora;
          _guardarDatoParaMapa(n);
        }
      });
    } catch (_) {
      setState(() => estado = 'Error al iniciar sensor');
    }
  }

  Future<void> _guardarDatoParaMapa(int valorLux) async {
    try {
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.medium,
        timeLimit: const Duration(seconds: 3),
      );

      final dato = SensorDataPoint(
        ubicacion: LatLng(pos.latitude, pos.longitude),
        valor: valorLux.toDouble(),
        tipo: TipoSensor.luminosidad,
      );

      await SensorDataRepository.agregarDatoLuminosidad(dato);

      
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Background(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: Text('Luxómetro',
              style: TextStyle(color: getTextColor(context))),
          iconTheme: IconThemeData(color: getTextColor(context)),
        ),
        body: Center(
          child: Container(
            padding: const EdgeInsets.all(30),
            decoration: futuristicBox(context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.light_mode,
                    color: Colors.yellow, size: 120),
                const SizedBox(height: 30),
                Text(
                  '$lux lx',
                  style: TextStyle(
                    fontSize: 50,
                    color: getTextColor(context),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  estado,
                  style: const TextStyle(
                    fontSize: 24,
                    color: Color(0xFF4DB6AC),
                  ),
                ),
                const SizedBox(height: 30),
                Text(
                  '📡 Los datos se guardan automáticamente\npara el Mapa de Información',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: getTextColorSecondary(context),
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class AcelerometroPage extends StatefulWidget {
  const AcelerometroPage({super.key});

  @override
  State<AcelerometroPage> createState() => _AcelerometroPageState();
}

class _AcelerometroPageState extends State<AcelerometroPage> {
  double x = 0, y = 0, z = 0, impacto = 0;
  List<FlSpot> puntos = [];
  double tiempo = 0;
  StreamSubscription? _sub;
  DateTime? _ultimoGuardado;

  // ── NUEVO: dónde se está detectando el bache (vereda o calle) ──
  UbicacionBache _ubicacionSeleccionada = UbicacionBache.calle;

  @override
  void initState() {
    super.initState();
    _sub = accelerometerEvents.listen((e) {
      if (!mounted) return;
      setState(() {
        x = e.x;
        y = e.y;
        z = e.z;
        impacto = x.abs() + y.abs() + z.abs();
        puntos.add(FlSpot(tiempo++, impacto));
        if (puntos.length > 40) puntos.removeAt(0);
      });

      final ahora = DateTime.now();
      if (impacto > 5 &&
          (_ultimoGuardado == null ||
              ahora.difference(_ultimoGuardado!).inSeconds >= 3)) {
        _ultimoGuardado = ahora;
        _guardarDatoParaMapa(impacto);
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _guardarDatoParaMapa(double impactoValor) async {
    try {
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.medium,
        timeLimit: const Duration(seconds: 3),
      );

      final dato = SensorDataPoint(
        ubicacion: LatLng(pos.latitude, pos.longitude),
        valor: impactoValor,
        tipo: TipoSensor.baches,
        ubicacionBache: _ubicacionSeleccionada, // ← guardamos vereda/calle
      );

      await SensorDataRepository.agregarDatoBaches(dato);
    } catch (_) {}
  }

  String _estado() {
    if (impacto > 35) return '¡POZO FUERTE DETECTADO!';
    if (impacto > 25) return 'Impacto moderado';
    return 'Camino estable';
  }

  // ── Selector visual Vereda / Calle ──
  Widget _selectorUbicacionBache() {
    Widget opcion(String label, IconData icon, UbicacionBache valor) {
      final bool activo = _ubicacionSeleccionada == valor;
      return Expanded(
        child: GestureDetector(
          onTap: () => setState(() => _ubicacionSeleccionada = valor),
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 4),
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              color: activo
                  ? const Color(0xFF4DB6AC).withOpacity(0.18)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: activo
                    ? const Color(0xFF4DB6AC)
                    : Colors.grey.withOpacity(0.4),
                width: activo ? 2 : 1,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon,
                    color:
                        activo ? const Color(0xFF4DB6AC) : Colors.grey,
                    size: 22),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: TextStyle(
                    color: activo
                        ? const Color(0xFF4DB6AC)
                        : Colors.grey,
                    fontWeight:
                        activo ? FontWeight.bold : FontWeight.normal,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: futuristicBox(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '¿Dónde estás detectando los baches?',
            style: TextStyle(
                color: getTextColorSecondary(context), fontSize: 12),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              opcion('En la vereda', Icons.directions_walk,
                  UbicacionBache.vereda),
              opcion('En la calle', Icons.directions_car,
                  UbicacionBache.calle),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Background(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: Text('Detector de Pozos',
              style: TextStyle(color: getTextColor(context))),
          iconTheme: IconThemeData(color: getTextColor(context)),
        ),
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              _selectorUbicacionBache(),
              const SizedBox(height: 15),
              Container(
                padding: const EdgeInsets.all(20),
                decoration: futuristicBox(context),
                child: Column(
                  children: [
                    const Icon(Icons.speed,
                        size: 100, color: Colors.cyanAccent),
                    const SizedBox(height: 20),
                    Text(
                      _estado(),
                      style: TextStyle(
                        color: getTextColor(context),
                        fontSize: 26,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 15),
                    Text(
                      'Impacto: ${impacto.toStringAsFixed(2)}',
                      style: const TextStyle(
                        color: Color(0xFF4DB6AC),
                        fontSize: 22,
                      ),
                    ),
                    const SizedBox(height: 15),
                    Text(
                      '📡 Los impactos > 5 se guardan\npara el Mapa de Información (${_ubicacionSeleccionada == UbicacionBache.vereda ? "Vereda" : "Calle"})',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: getTextColorSecondary(context),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 25),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(20),
                  decoration: futuristicBox(context),
                  child: LineChart(
                    LineChartData(
                      backgroundColor: Colors.transparent,
                      minY: 0,
                      maxY: 50,
                      gridData: FlGridData(
                          show: true, drawVerticalLine: false),
                      borderData: FlBorderData(show: false),
                      titlesData: FlTitlesData(show: false),
                      lineBarsData: [
                        LineChartBarData(
                          spots: puntos,
                          isCurved: true,
                          barWidth: 4,
                          color: const Color(0xFF00E5FF),
                          dotData: FlDotData(show: false),
                          belowBarData: BarAreaData(
                            show: true,
                            color: const Color(0xFF00E5FF)
                                .withOpacity(0.2),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(20),
                decoration: futuristicBox(context),
                child: Column(
                  children: [
                    SensorText('X', x),
                    const SizedBox(height: 10),
                    SensorText('Y', y),
                    const SizedBox(height: 10),
                    SensorText('Z', z),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  COLORES UNIFICADOS PARA MAPA DE INFORMACIÓN
// ─────────────────────────────────────────────
class InfoMapColors {
  static Color getBaseColor(double valor, double maxValor) {
    double proporcion = (valor / maxValor).clamp(0.0, 1.0);

    if (proporcion >= 0.8) return const Color(0xFFF44336); // Alto - Rojo
    if (proporcion >= 0.6) return const Color(0xFFFF9800); // Medio Alto - Naranja
    if (proporcion >= 0.4) return const Color(0xFFFFC107); // Medio - Amarillo
    if (proporcion >= 0.2) return const Color(0xFF4CAF50); // Medio Bajo - Verde
    return const Color(0xFF2196F3); // Bajo - Azul
  }

  // Mismo degradado que la leyenda, pero en formato que entiende
  // flutter_map_heatmap (Map<double, MaterialColor>). Los "stops" (0.2,
  // 0.4, 0.6, 0.8, 1.0) son la proporción del valor respecto al máximo,
  // igual que en getBaseColor de arriba.
  static Map<double, MaterialColor> gradienteMapaCalor = {
    0.2: Colors.blue,
    0.4: Colors.green,
    0.6: Colors.amber,
    0.8: Colors.orange,
    1.0: Colors.red,
  };
}

// ─────────────────────────────────────────────
//  MAPA DE INFORMACIÓN (CON MAPA DE CALOR REAL)
// ─────────────────────────────────────────────
class MapaInformacionPage extends StatefulWidget {
  final VoidCallback? onVerMapaGPS;

  const MapaInformacionPage({super.key, this.onVerMapaGPS});

  @override
  State<MapaInformacionPage> createState() => _MapaInformacionPageState();
}

class _MapaInformacionPageState extends State<MapaInformacionPage> {
  final MapController _mapController = MapController();
  bool _mostrarLuminosidad = true;
  bool _mostrarBaches = false;
  String _capaActiva = 'Luminosidad';

  // ── NUEVO: filtro de baches (null = todos, vereda o calle) ──
  UbicacionBache? _filtroBaches;

  // Le avisa a cada HeatMapLayer que tiene que regenerar su imagen
  // (por ejemplo cuando cambian los datos o se prende/apaga una capa).
  final StreamController<void> _heatmapResetStream =
      StreamController<void>.broadcast();

  LatLng? _miUbicacion;
  List<SensorDataPoint> _datosLuminosidad = [];
  List<SensorDataPoint> _datosBaches = [];
  bool _cargandoUbicacion = true;
  String? _errorUbicacion;

  // ── NUEVO: datos de baches ya filtrados según _filtroBaches ──
  List<SensorDataPoint> get _datosBachesFiltrados {
    if (_filtroBaches == null) return _datosBaches;
    return _datosBaches
        .where((d) => d.ubicacionBache == _filtroBaches)
        .toList();
  }

  @override
  void initState() {
    super.initState();
    _obtenerUbicacionYCargarDatos();
  }

  @override
  void dispose() {
    _heatmapResetStream.close();
    super.dispose();
  }

  Future<void> _obtenerUbicacionYCargarDatos() async {
    setState(() {
      _cargandoUbicacion = true;
      _errorUbicacion = null;
    });

    try {
      final servicioActivo = await Geolocator.isLocationServiceEnabled();
      if (!servicioActivo) {
        setState(() {
          _cargandoUbicacion = false;
          _errorUbicacion = 'Activá el GPS para ver el mapa de información';
        });
        return;
      }

      LocationPermission permiso = await Geolocator.checkPermission();
      if (permiso == LocationPermission.denied) {
        permiso = await Geolocator.requestPermission();
      }
      if (permiso == LocationPermission.denied ||
          permiso == LocationPermission.deniedForever) {
        setState(() {
          _cargandoUbicacion = false;
          _errorUbicacion = 'Permiso de ubicación denegado';
        });
        return;
      }

      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 10),
      );

      final miPos = LatLng(pos.latitude, pos.longitude);

      setState(() {
        _miUbicacion = miPos;
        _cargandoUbicacion = false;
      });

      await _cargarDatosDesdeFirestore();

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _mapController.move(miPos, 15);
        }
      });
    } catch (e) {
      setState(() {
        _cargandoUbicacion = false;
        _errorUbicacion = 'No se pudo obtener tu ubicación: ${e.toString()}';
      });
    }
  }

  // ── Carga real de los puntos de sensores desde Firestore ──
  // (antes leía de la lista en memoria SensorDataRepository, que se
  // pierde al reiniciar la app; ahora trae los datos persistidos)
  Future<void> _cargarDatosDesdeFirestore() async {
    try {
      final snapshot =
          await FirebaseFirestore.instance.collection('sensores').get();

      final List<SensorDataPoint> luminosidad = [];
      final List<SensorDataPoint> baches = [];

      for (final doc in snapshot.docs) {
        final data = doc.data();
        final tipo = data['tipo'] as String?;
        final lat = (data['lat'] as num?)?.toDouble();
        final lng = (data['lng'] as num?)?.toDouble();
        final valor = (data['valor'] as num?)?.toDouble();
        final ts = data['timestamp'];
        final ubicacionBacheStr = data['ubicacionBache'] as String?;

        if (tipo == null || lat == null || lng == null || valor == null) {
          continue;
        }

        final punto = SensorDataPoint(
          ubicacion: LatLng(lat, lng),
          valor: valor,
          tipo: tipo == 'luminosidad'
              ? TipoSensor.luminosidad
              : TipoSensor.baches,
          timestamp: ts is Timestamp ? ts.toDate() : null,
          ubicacionBache: ubicacionBacheStr == 'vereda'
              ? UbicacionBache.vereda
              : ubicacionBacheStr == 'calle'
                  ? UbicacionBache.calle
                  : null,
        );

        if (tipo == 'luminosidad') {
          luminosidad.add(punto);
        } else if (tipo == 'baches') {
          baches.add(punto);
        }
      }

      if (!mounted) return;
      setState(() {
        _datosLuminosidad = luminosidad;
        _datosBaches = baches;
      });
    } catch (e) {
      debugPrint('Error al cargar datos de sensores desde Firestore: $e');
    }
  }

  void _actualizarCapas() {
    setState(() {
      if (_mostrarLuminosidad && _mostrarBaches) {
        _capaActiva = 'Ambas capas';
      } else if (_mostrarLuminosidad) {
        _capaActiva = 'Luminosidad';
      } else if (_mostrarBaches) {
        _capaActiva = _filtroBaches == null
            ? 'Baches'
            : _filtroBaches == UbicacionBache.vereda
                ? 'Baches (Vereda)'
                : 'Baches (Calle)';
      } else {
        _capaActiva = 'Ninguna';
      }
    });
  }

  double _getMaxValor(List<SensorDataPoint> datos) {
    if (datos.isEmpty) return 100;
    return datos.map((d) => d.valor).reduce(max);
  }

  // ── NUEVO: menú que aparece al tocar el filtro "Baches" ──
  // Le da al usuario la opción de ver TODOS los baches, solo los que
  // están "En la vereda" o solo los que están "En la calle".
  void _mostrarOpcionesBaches() {
    bool isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet(
      context: context,
      backgroundColor: isDark ? const Color(0xFF101623) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => Padding(
        padding: const EdgeInsets.all(25),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '🕳️ Filtrar Baches',
              style: TextStyle(
                  color: getTextColor(context),
                  fontSize: 22,
                  fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(
              'Elegí qué baches querés ver en el mapa',
              style: TextStyle(
                  color: getTextColorSecondary(context), fontSize: 13),
            ),
            const SizedBox(height: 15),
            ListTile(
              leading: Icon(
                Icons.select_all,
                color: _mostrarBaches && _filtroBaches == null
                    ? const Color(0xFFF44336)
                    : getTextColorSecondary(context),
              ),
              title: Text('Todos los baches',
                  style: TextStyle(color: getTextColor(context))),
              trailing: _mostrarBaches && _filtroBaches == null
                  ? const Icon(Icons.check_circle,
                      color: Color(0xFFF44336))
                  : null,
              onTap: () {
                setState(() {
                  _mostrarBaches = true;
                  _filtroBaches = null;
                });
                _actualizarCapas();
                Navigator.pop(context);
              },
            ),
            ListTile(
              leading: Icon(
                Icons.directions_walk,
                color: _mostrarBaches && _filtroBaches == UbicacionBache.vereda
                    ? const Color(0xFFF44336)
                    : getTextColorSecondary(context),
              ),
              title: Text('En la vereda',
                  style: TextStyle(color: getTextColor(context))),
              trailing:
                  _mostrarBaches && _filtroBaches == UbicacionBache.vereda
                      ? const Icon(Icons.check_circle,
                          color: Color(0xFFF44336))
                      : null,
              onTap: () {
                setState(() {
                  _mostrarBaches = true;
                  _filtroBaches = UbicacionBache.vereda;
                });
                _actualizarCapas();
                Navigator.pop(context);
              },
            ),
            ListTile(
              leading: Icon(
                Icons.directions_car,
                color: _mostrarBaches && _filtroBaches == UbicacionBache.calle
                    ? const Color(0xFFF44336)
                    : getTextColorSecondary(context),
              ),
              title: Text('En la calle',
                  style: TextStyle(color: getTextColor(context))),
              trailing:
                  _mostrarBaches && _filtroBaches == UbicacionBache.calle
                      ? const Icon(Icons.check_circle,
                          color: Color(0xFFF44336))
                      : null,
              onTap: () {
                setState(() {
                  _mostrarBaches = true;
                  _filtroBaches = UbicacionBache.calle;
                });
                _actualizarCapas();
                Navigator.pop(context);
              },
            ),
            if (_mostrarBaches) ...[
              const SizedBox(height: 8),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.visibility_off, color: Colors.grey),
                title: Text('Ocultar capa de baches',
                    style: TextStyle(color: getTextColorSecondary(context))),
                onTap: () {
                  setState(() {
                    _mostrarBaches = false;
                    _filtroBaches = null;
                  });
                  _actualizarCapas();
                  Navigator.pop(context);
                },
              ),
            ],
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    bool isDark = Theme.of(context).brightness == Brightness.dark;

    if (_cargandoUbicacion) {
      return Background(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(color: Color(0xFF4DB6AC)),
              const SizedBox(height: 20),
              Text(
                'Cargando mapa de información...',
                style: TextStyle(
                  color: getTextColorSecondary(context),
                  fontSize: 16,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_errorUbicacion != null) {
      return Background(
        child: Center(
          child: Container(
            margin: const EdgeInsets.all(30),
            padding: const EdgeInsets.all(30),
            decoration: futuristicBox(context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.location_off,
                    color: Colors.redAccent, size: 80),
                const SizedBox(height: 20),
                Text(
                  _errorUbicacion!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: getTextColor(context),
                    fontSize: 16,
                  ),
                ),
                const SizedBox(height: 25),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF4DB6AC),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18)),
                  ),
                  onPressed: _obtenerUbicacionYCargarDatos,
                  icon: const Icon(Icons.refresh, color: Colors.black),
                  label: const Text(
                    'Reintentar',
                    style: TextStyle(
                        color: Colors.black, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final maxLuz = _getMaxValor(_datosLuminosidad);
    final datosBachesFiltrados = _datosBachesFiltrados;
    final maxBaches = _getMaxValor(datosBachesFiltrados);

    // Después de cada build, le avisamos al mapa de calor que se
    // regenere. Así siempre refleja los datos y filtros actuales
    // (mismo patrón que usa el ejemplo oficial de flutter_map_heatmap).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _heatmapResetStream.add(null);
    });

    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: _miUbicacion!,
            initialZoom: 15,
            minZoom: 10,
            maxZoom: 19,
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.maphion.app',
            ),
            if (_mostrarLuminosidad && _datosLuminosidad.isNotEmpty)
              _buildHeatMapLayer(_datosLuminosidad, maxLuz),
            if (_mostrarBaches && datosBachesFiltrados.isNotEmpty)
              _buildHeatMapLayer(datosBachesFiltrados, maxBaches),
            MarkerLayer(
              markers: [
                Marker(
                  point: _miUbicacion!,
                  width: 35,
                  height: 35,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF4DB6AC),
                          borderRadius: BorderRadius.circular(5),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.3),
                              blurRadius: 5,
                            ),
                          ],
                        ),
                        child: const Text(
                          '📍',
                          style: TextStyle(fontSize: 14),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
        Positioned(
          top: MediaQuery.of(context).padding.top + 10,
          left: 16,
          right: 16,
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: (isDark ? const Color(0xFF1E1E2C) : Colors.white)
                  .withOpacity(0.95),
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.2),
                  blurRadius: 15,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Icon(Icons.info_outline,
                        color: Color(0xFF4DB6AC), size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Mapa de Información - $_capaActiva',
                        style: TextStyle(
                          color: isDark ? Colors.white : Colors.black87,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _buildFilterChip(
                      label: '💡 Luz',
                      active: _mostrarLuminosidad,
                      color: const Color(0xFFFFC107),
                      onTap: () {
                        setState(() {
                          _mostrarLuminosidad = !_mostrarLuminosidad;
                        });
                        _actualizarCapas();
                      },
                    ),
                    // ── Al tocar "Baches" se abre el menú con las
                    // opciones "En la vereda" / "En la calle" / "Todos" ──
                    _buildFilterChip(
                      label: _filtroBaches == null
                          ? '🕳️ Baches'
                          : _filtroBaches == UbicacionBache.vereda
                              ? '🕳️ Vereda'
                              : '🕳️ Calle',
                      active: _mostrarBaches,
                      color: const Color(0xFFF44336),
                      onTap: _mostrarOpcionesBaches,
                    ),
                    _buildFilterChip(
                      label: '🗑️',
                      active: false,
                      color: Colors.grey,
                      onTap: () {
                        setState(() {
                          SensorDataRepository.limpiarDatos();
                          _datosLuminosidad = [];
                          _datosBaches = [];
                        });
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Datos limpiados correctamente'),
                            backgroundColor: Color(0xFF4DB6AC),
                            duration: Duration(seconds: 2),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (_datosLuminosidad.isEmpty && _datosBaches.isEmpty)
          Positioned(
            top: MediaQuery.of(context).padding.top + 115,
            left: 16,
            right: 16,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: (isDark ? const Color(0xFF1E1E2C) : Colors.white)
                    .withOpacity(0.95),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: const Color(0xFF4DB6AC).withOpacity(0.5),
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.info_outline,
                      color: Color(0xFF4DB6AC), size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '¡Usá el Luxómetro y el Detector de Pozos en la pestaña Sensores! Los datos aparecerán acá.',
                      style: TextStyle(
                        color: getTextColor(context),
                        fontSize: 12,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_mostrarLuminosidad && _datosLuminosidad.isNotEmpty ||
            _mostrarBaches && datosBachesFiltrados.isNotEmpty)
          Positioned(
            bottom: 90,
            left: 16,
            right: 16,
            child: _buildLeyenda(isDark),
          ),
        Positioned(
          bottom: 24,
          right: 16,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FloatingActionButton.small(
                heroTag: 'ver_mapa_gps',
                backgroundColor: const Color(0xFF4DB6AC),
                onPressed: widget.onVerMapaGPS,
                tooltip: 'Ver mapa GPS',
                child: const Icon(Icons.gps_fixed, color: Colors.black),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'centrar_mapa_info',
                backgroundColor:
                    isDark ? const Color(0xFF1E1E2C) : Colors.white,
                onPressed: () {
                  _mapController.move(_miUbicacion!, 15);
                },
                child:
                    const Icon(Icons.my_location, color: Color(0xFF4DB6AC)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ─────────────────────────────────────────────
  //  MAPA DE CALOR (reemplaza a _buildGradientLayer)
  // ─────────────────────────────────────────────
  //
  // Antes: dibujaba 3 círculos (Marker) por cada punto.
  // Ahora: arma una lista de WeightedLatLng (ubicación + intensidad 0-1)
  // y se la pasa a HeatMapLayer, que genera una única imagen de densidad
  // continua para todos los puntos de esa capa. Esto es lo que produce
  // el efecto "mapa de calor" real de tu imagen de referencia.
  Widget _buildHeatMapLayer(List<SensorDataPoint> datos, double maxValor) {
    final puntosConPeso = datos.map((punto) {
      final proporcion = (punto.valor / maxValor).clamp(0.0, 1.0);
      // Intensidad mínima de 0.05 para que ningún punto quede invisible.
      return WeightedLatLng(punto.ubicacion, proporcion < 0.05 ? 0.05 : proporcion);
    }).toList();

    return HeatMapLayer(
      heatMapDataSource: InMemoryHeatMapDataSource(data: puntosConPeso),
      heatMapOptions: HeatMapOptions(
        gradient: InfoMapColors.gradienteMapaCalor,
        minOpacity: 0.25,
      ),
      reset: _heatmapResetStream.stream,
    );
  }

  Widget _buildFilterChip({
    required String label,
    required bool active,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active ? color.withOpacity(0.2) : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: active ? color : Colors.grey.shade400,
            width: active ? 2 : 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? color : Colors.grey,
            fontWeight: active ? FontWeight.bold : FontWeight.normal,
            fontSize: 11,
          ),
        ),
      ),
    );
  }

  Widget _buildLeyenda(bool isDark) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: (isDark ? const Color(0xFF1E1E2C) : Colors.white)
            .withOpacity(0.92),
        borderRadius: BorderRadius.circular(10),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.15),
            blurRadius: 8,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '📊 Escala de valores',
            style: TextStyle(
              color: isDark ? Colors.white70 : Colors.black54,
              fontSize: 9,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _buildLeyendaItem('Bajo', const Color(0xFF2196F3)),
                _buildLeyendaItem('Medio Bajo', const Color(0xFF4CAF50)),
                _buildLeyendaItem('Medio', const Color(0xFFFFC107)),
                _buildLeyendaItem('Medio Alto', const Color(0xFFFF9800)),
                _buildLeyendaItem('Alto', const Color(0xFFF44336)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLeyendaItem(String label, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              gradient: RadialGradient(
                colors: [
                  color.withOpacity(0.8),
                  color.withOpacity(0.3),
                  color.withOpacity(0.0),
                ],
              ),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(height: 1),
          Text(
            label,
            style: const TextStyle(fontSize: 6, color: Colors.grey),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  MAPA (con reportes)
// ─────────────────────────────────────────────
class MapaPage extends StatefulWidget {
  const MapaPage({super.key});

  @override
  State<MapaPage> createState() => _MapaPageState();
}


class _MapaPageState extends State<MapaPage> { LatLng _posicion = const LatLng(-34.6037, -58.3816);
  bool _cargando = true;
  bool _permisoDenegado = false;
  String? _error;
  final MapController _mapController = MapController();
  bool _siguiendoGPS = false;
  StreamSubscription<Position>? _gpsSub;

  @override
  void initState() {
    super.initState();
    _obtenerUbicacionInicial();
  }

  @override
  void dispose() {
    _gpsSub?.cancel();
    super.dispose();
  }

  Future<void> _obtenerUbicacionInicial() async {
    setState(() {
      _cargando = true;
      _error = null;
      _permisoDenegado = false;
    });
    try {
      final servicioActivo = await Geolocator.isLocationServiceEnabled();
      if (!servicioActivo) {
        if (mounted) {
          setState(() {
            _cargando = false;
            _error =
                'El servicio de ubicación está desactivado.\nActivalo en la configuración del dispositivo.';
          });
        }
        return;
      }
      LocationPermission permiso = await Geolocator.checkPermission();
      if (permiso == LocationPermission.denied) {
        permiso = await Geolocator.requestPermission();
      }
      if (permiso == LocationPermission.denied ||
          permiso == LocationPermission.deniedForever) {
        if (mounted) {
          setState(() {
            _cargando = false;
            _permisoDenegado = true;
          });
        }
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 15),
      );
      if (mounted) {
        setState(() {
          _posicion = LatLng(pos.latitude, pos.longitude);
          _cargando = false;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _mapController.move(_posicion, 16);
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _cargando = false;
          _error = 'No se pudo obtener la ubicación.\n${e.toString()}';
        });
      }
    }
  }

  void _toggleSeguimiento() {
    if (_siguiendoGPS) {
      _gpsSub?.cancel();
      setState(() => _siguiendoGPS = false);
    } else {
      setState(() => _siguiendoGPS = true);
      _gpsSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 5,
        ),
      ).listen((pos) {
        if (!mounted) return;
        final nueva = LatLng(pos.latitude, pos.longitude);
        setState(() => _posicion = nueva);
        _mapController.move(nueva, _mapController.camera.zoom);
      });
    }
  }

  void _centrarEnMiUbicacion() {
    _mapController.move(_posicion, 16);
  }

  // ── Diálogo con la información del reporte ──
  void _mostrarInfoReporte(BuildContext context, Map<String, dynamic> data) {
    final String descripcion = data['descripcion'] ?? 'Sin descripción';
    final String ubicacion = data['ubicacion'] ?? 'Coordenadas no disponibles';
    final String? imagenUrl = data['imagenUrl'];
    final Timestamp? fecha = data['fecha'];

    bool isDark = Theme.of(context).brightness == Brightness.dark;

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E2C) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Colors.redAccent),
            const SizedBox(width: 8),
            Text('Reporte', style: TextStyle(color: getTextColor(context))),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                descripcion,
                style: TextStyle(
                  color: getTextColor(context),
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Icon(Icons.location_on, color: Color(0xFF4DB6AC), size: 18),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      ubicacion,
                      style: TextStyle(color: getTextColorSecondary(context), fontSize: 14),
                    ),
                  ),
                ],
              ),
              if (fecha != null) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Icon(Icons.access_time, color: Color(0xFF4DB6AC), size: 18),
                    const SizedBox(width: 6),
                    Text(
                      '${fecha.toDate().day.toString().padLeft(2, '0')}/'
                      '${fecha.toDate().month.toString().padLeft(2, '0')}/'
                      '${fecha.toDate().year}  '
                      '${fecha.toDate().hour.toString().padLeft(2, '0')}:'
                      '${fecha.toDate().minute.toString().padLeft(2, '0')}',
                      style: TextStyle(color: getTextColorSecondary(context), fontSize: 14),
                    ),
                  ],
                ),
              ],
              if (imagenUrl != null && imagenUrl.isNotEmpty) ...[
                const SizedBox(height: 16),
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.network(
                    imagenUrl,
                    height: 150,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    loadingBuilder: (_, child, progress) =>
                        progress == null ? child : const Center(child: CircularProgressIndicator()),
                    errorBuilder: (_, __, ___) =>
                        const Icon(Icons.broken_image, size: 60, color: Colors.grey),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Cerrar', style: TextStyle(color: getTextColorSecondary(context))),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    bool isDark = Theme.of(context).brightness == Brightness.dark;

    if (_cargando) {
      return Background(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(color: Color(0xFF4DB6AC)),
              const SizedBox(height: 20),
              Text(
                'Obteniendo ubicación...',
                style: TextStyle(color: getTextColorSecondary(context), fontSize: 16),
              ),
            ],
          ),
        ),
      );
    }

    if (_permisoDenegado) {
      return Background(
        child: Center(
          child: Container(
            margin: const EdgeInsets.all(30),
            padding: const EdgeInsets.all(30),
            decoration: futuristicBox(context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.location_off, color: Colors.redAccent, size: 80),
                const SizedBox(height: 20),
                Text(
                  'Permiso de ubicación denegado',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: getTextColor(context),
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Para usar el mapa, habilitá el permiso de ubicación en la configuración de la app.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: getTextColorSecondary(context), fontSize: 15),
                ),
                const SizedBox(height: 25),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF4DB6AC),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                  ),
                  onPressed: () => Geolocator.openAppSettings(),
                  icon: const Icon(Icons.settings, color: Colors.black),
                  label: const Text(
                    'Abrir configuración',
                    style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: _obtenerUbicacionInicial,
                  child: const Text('Reintentar', style: TextStyle(color: Color(0xFF4DB6AC))),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_error != null) {
      return Background(
        child: Center(
          child: Container(
            margin: const EdgeInsets.all(30),
            padding: const EdgeInsets.all(30),
            decoration: futuristicBox(context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, color: Colors.orangeAccent, size: 80),
                const SizedBox(height: 20),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: getTextColorSecondary(context), fontSize: 15),
                ),
                const SizedBox(height: 25),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF4DB6AC),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                  ),
                  onPressed: _obtenerUbicacionInicial,
                  icon: const Icon(Icons.refresh, color: Colors.black),
                  label: const Text(
                    'Reintentar',
                    style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: _posicion,
              initialZoom: 16,
              minZoom: 3,
              maxZoom: 19,
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.maphion.app',
                fallbackUrl: 'https://a.tile.openstreetmap.org/{z}/{x}/{y}.png',
              ),

              // ── Marcador de mi ubicación ──
              MarkerLayer(
                markers: [
                  Marker(
                    point: _posicion,
                    width: 60,
                    height: 60,
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0.7, end: 1.0),
                      duration: const Duration(milliseconds: 600),
                      curve: Curves.elasticOut,
                      builder: (_, v, child) => Transform.scale(scale: v, child: child),
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: const Color(0xFF4DB6AC).withOpacity(0.25),
                          border: Border.all(color: const Color(0xFF4DB6AC), width: 3),
                        ),
                        child: const Icon(Icons.my_location, color: Color(0xFF4DB6AC), size: 30),
                      ),
                    ),
                  ),
                ],
              ),

              // ── Marcadores de reportes (StreamBuilder) ──
              StreamBuilder<QuerySnapshot>(
                stream: FirebaseFirestore.instance.collection('reportes').snapshots(),
                builder: (context, snapshot) {
                  List<Marker> markers = [];

                  if (snapshot.hasData) {
                    for (var doc in snapshot.data!.docs) {
                      final data = doc.data() as Map<String, dynamic>;
                      final lat = data['latitud'] as double?;
                      final lng = data['longitud'] as double?;

                      if (lat != null && lng != null) {
                        markers.add(
                          Marker(
                            point: LatLng(lat, lng),
                            width: 44,
                            height: 44,
                            child: GestureDetector(
                              onTap: () => _mostrarInfoReporte(context, data),
                              child: Container(
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Colors.redAccent,
                                  border: Border.all(color: Colors.white, width: 2),
                                  boxShadow: const [
                                    BoxShadow(color: Colors.black38, blurRadius: 6, offset: Offset(0, 2)),
                                  ],
                                ),
                                child: const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 24),
                              ),
                            ),
                          ),
                        );
                      }
                    }
                  }

                  // Si no hay reportes, devolvemos un MarkerLayer vacío
                  return MarkerLayer(markers: markers);
                },
              ),
            ],
          ),

          // ── UI adicional (botones, indicador de GPS, etc.) ──
          Positioned(
            bottom: 16,
            left: 16,
            right: 80,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: (isDark ? const Color(0xFF0B1020) : Colors.white).withOpacity(0.85),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: isDark ? Colors.white12 : Colors.grey.shade300),
              ),
              child: Text(
                'Lat: ${_posicion.latitude.toStringAsFixed(5)}   Lng: ${_posicion.longitude.toStringAsFixed(5)}',
                style: TextStyle(color: getTextColorSecondary(context), fontSize: 12),
                textAlign: TextAlign.center,
              ),
            ),
          ),
          Positioned(
            bottom: 16,
            right: 16,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FloatingActionButton(
                  heroTag: 'gps_toggle',
                  backgroundColor: _siguiendoGPS ? const Color(0xFF4DB6AC) : (isDark ? const Color(0xFF101623) : Colors.white),
                  onPressed: _toggleSeguimiento,
                  tooltip: _siguiendoGPS ? 'Detener seguimiento' : 'Seguir en tiempo real',
                  child: Icon(
                    _siguiendoGPS ? Icons.gps_fixed : Icons.gps_not_fixed,
                    color: _siguiendoGPS ? Colors.black : const Color(0xFF4DB6AC),
                  ),
                ),
                const SizedBox(height: 10),
                FloatingActionButton(
                  heroTag: 'centrar',
                  backgroundColor: isDark ? const Color(0xFF101623) : Colors.white,
                  onPressed: _centrarEnMiUbicacion,
                  tooltip: 'Centrar en mi ubicación',
                  child: const Icon(Icons.my_location, color: Color(0xFF4DB6AC)),
                ),
                const SizedBox(height: 10),
                FloatingActionButton(
                  heroTag: 'recargar',
                  backgroundColor: isDark ? const Color(0xFF101623) : Colors.white,
                  onPressed: _obtenerUbicacionInicial,
                  tooltip: 'Actualizar ubicación',
                  child: const Icon(Icons.refresh, color: Color(0xFF4DB6AC)),
                ),
              ],
            ),
          ),
          if (_siguiendoGPS)
            Positioned(
              top: MediaQuery.of(context).padding.top + 12,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF4DB6AC).withOpacity(0.9),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.gps_fixed, color: Colors.black, size: 16),
                      SizedBox(width: 6),
                      Text(
                        'Seguimiento GPS activo',
                        style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
  }

// ─────────────────────────────────────────────
//  PERFIL  (usa Firebase para cerrar sesión
//           y cambiar contraseña)
// ─────────────────────────────────────────────
class PerfilPage extends StatefulWidget {
  final String nombre;
  const PerfilPage({super.key, required this.nombre});

  @override
  State<PerfilPage> createState() => _PerfilPageState();
}

class _PerfilPageState extends State<PerfilPage> {
  final List<IconData> _avatares = [
    Icons.person,
    Icons.support_agent,
    Icons.psychology,
    Icons.face,
    Icons.supervised_user_circle,
  ];
  final ImagePicker _picker = ImagePicker();

Future<void> _obtenerImagen(ImageSource fuente) async {
  final XFile? img = await _picker.pickImage(
    source: fuente,
    imageQuality: 85,
    maxWidth: 800,   // ← nunca más de 800px de ancho
    maxHeight: 800,  // ← nunca más de 800px de alto
  );
    if (img == null) return;

    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    // Mostramos el ícono de carga (opcional: podrías usar un flag _subiendo)
    try {
      // dart:io File no existe en la web: leemos los bytes, que funciona
      // igual en mobile y en web.
      final Uint8List bytes = await img.readAsBytes();

      // Nombre FIJO por usuario (coincide con lo que exigen las Storage
      // Rules: "allow update/delete: uid == archivo.split('.')[0]").
      // Al ser siempre el mismo nombre, cada foto nueva sobrescribe la
      // anterior automáticamente, sin dejar archivos huérfanos.
      final Reference ref =
          FirebaseStorage.instance.ref().child('perfiles/${user.uid}.jpg');
      await ref.putData(bytes, SettableMetadata(contentType: 'image/jpeg'));
      final String url = await ref.getDownloadURL();

      // ── Fuente de verdad: Firestore, atado al uid (no SharedPreferences) ──
      await FirebaseFirestore.instance.collection('usuarios').doc(user.uid).set({
        'usaAvatar': false,
        'fotoUrl': url,
      }, SetOptions(merge: true));
      perfilNotifier.value = DatosPerfil(
        usaAvatar: false,
        fotoUrl: url,
        iconoCode: perfilNotifier.value.iconoCode,
      );
    } on FirebaseException catch (e) {
      debugPrint('Error al subir foto de perfil: ${e.code} | ${e.message}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('No se pudo subir la foto (${e.code}).'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } catch (e) {
      debugPrint('Error inesperado al subir foto de perfil: $e');
    }
  }

  void _menuFotoPerfil() {
    bool isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet(
      context: context,
      backgroundColor:
          isDark ? const Color(0xFF101623) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => Padding(
        padding: const EdgeInsets.all(25),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Actualizar Foto de Perfil',
              style: TextStyle(
                  color: getTextColor(context),
                  fontSize: 22,
                  fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 20),
            ListTile(
              leading:
                  const Icon(Icons.camera_alt, color: Color(0xFF4DB6AC)),
              title: Text('Sacar una foto',
                  style: TextStyle(color: getTextColor(context))),
              onTap: () {
                Navigator.pop(context);
                _obtenerImagen(ImageSource.camera);
              },
            ),
            ListTile(
              leading: const Icon(Icons.photo_library,
                  color: Color(0xFF4DB6AC)),
              title: Text('Buscar de la galería',
                  style: TextStyle(color: getTextColor(context))),
              onTap: () {
                Navigator.pop(context);
                _obtenerImagen(ImageSource.gallery);
              },
            ),
            ListTile(
              leading: const Icon(Icons.face_retouching_natural,
                  color: Color(0xFF4DB6AC)),
              title: Text('Elegir un avatar',
                  style: TextStyle(color: getTextColor(context))),
              onTap: () {
                Navigator.pop(context);
                _selectorAvatares();
              },
            ),
            const SizedBox(height: 15),
          ],
        ),
      ),
    );
  }

  void _selectorAvatares() {
    bool isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet(
      context: context,
      backgroundColor:
          isDark ? const Color(0xFF101623) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => Padding(
        padding: const EdgeInsets.all(25),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Seleccionar Avatar',
                style: TextStyle(
                    color: getTextColor(context),
                    fontSize: 22,
                    fontWeight: FontWeight.bold)),
            const SizedBox(height: 20),
            ValueListenableBuilder<DatosPerfil>(
              valueListenable: perfilNotifier,
              builder: (_, perfil, __) => Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: _avatares.map((icon) {
                  final sel = perfil.usaAvatar &&
                      perfil.iconoCode == icon.codePoint;
                  return InkWell(
                    onTap: () async {
                      final user = FirebaseAuth.instance.currentUser;
                      if (user != null) {
                        // ── Fuente de verdad: Firestore, atado al uid ──
                        await FirebaseFirestore.instance
                            .collection('usuarios')
                            .doc(user.uid)
                            .set({
                          'usaAvatar': true,
                          'iconoCode': icon.codePoint,
                        }, SetOptions(merge: true));
                      }
                      perfilNotifier.value = DatosPerfil(
                        usaAvatar: true,
                        fotoUrl: perfil.fotoUrl,
                        iconoCode: icon.codePoint,
                      );
                      if (mounted) Navigator.pop(context);
                    },
                    child: CircleAvatar(
                      radius: 30,
                      backgroundColor: sel
                          ? const Color(0xFF4DB6AC)
                          : getTextColor(context).withOpacity(0.05),
                      child: Icon(icon,
                          color: sel ? Colors.black : Colors.white,
                          size: 32),
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 15),
          ],
        ),
      ),
    );
  }

  // ── Cambiar contraseña usando Firebase Auth ──
  void _dialogoCambiarContrasena() {
    final nuevaCtrl = TextEditingController();
    final repetirCtrl = TextEditingController();
    bool isDark = Theme.of(context).brightness == Brightness.dark;

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor:
            isDark ? const Color(0xFF101623) : Colors.white,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(28)),
        title: Text('Cambiar Contraseña',
            style: TextStyle(
                color: getTextColor(context),
                fontWeight: FontWeight.bold)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _campoPasswordSimple(
                  context, nuevaCtrl, 'Nueva contraseña'),
              const SizedBox(height: 15),
              _campoPasswordSimple(
                  context, repetirCtrl, 'Repetir contraseña'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Cancelar',
                style:
                    TextStyle(color: getTextColorSecondary(context))),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF4DB6AC)),
            onPressed: () async {
              final nueva = nuevaCtrl.text.trim();
              final rep = repetirCtrl.text.trim();

              if (nueva.isEmpty || rep.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                      content: Text('Completá todos los campos'),
                      backgroundColor: Colors.redAccent),
                );
                return;
              }
              if (nueva.length < 6) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                      content: Text(
                          'La contraseña debe tener al menos 6 caracteres'),
                      backgroundColor: Colors.redAccent),
                );
                return;
              }
              if (!nueva.contains(RegExp(r'[A-Z]'))) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                      content: Text(
                          'La contraseña debe tener al menos una letra mayúscula'),
                      backgroundColor: Colors.redAccent),
                );
                return;
              }
              if (nueva != rep) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                      content: Text('Las contraseñas no coinciden'),
                      backgroundColor: Colors.redAccent),
                );
                return;
              }

              // ── Actualizar contraseña en Firebase ──
              try {
                await FirebaseAuth.instance.currentUser
                    ?.updatePassword(nueva);
                if (!context.mounted) return;
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Contraseña cambiada con éxito'),
                    backgroundColor: Colors.green,
                  ),
                );
              } on FirebaseAuthException catch (e) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                        e.code == 'requires-recent-login'
                            ? 'Cerrá sesión y volvé a ingresar antes de cambiar la contraseña'
                            : 'Error: ${e.message}'),
                    backgroundColor: Colors.redAccent,
                  ),
                );
              }
            },
            child: const Text('Guardar',
                style: TextStyle(color: Colors.black)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Background(
      child: Center(
        child: Container(
          padding: const EdgeInsets.all(30),
          decoration: futuristicBox(context),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                onTap: _menuFotoPerfil,
                child: Stack(
                  alignment: Alignment.bottomRight,
                  children: [
                    ValueListenableBuilder<DatosPerfil>(
                      valueListenable: perfilNotifier,
                      builder: (_, perfil, __) => CircleAvatar(
                        radius: 50,
                        backgroundColor: const Color(0xFF4DB6AC),
                        backgroundImage: !perfil.usaAvatar &&
                                perfil.fotoUrl != null
                            ? NetworkImage(perfil.fotoUrl!)
                            : null,
                        child: perfil.usaAvatar
                            ? Icon(
                                IconData(perfil.iconoCode,
                                    fontFamily: 'MaterialIcons'),
                                color: Colors.white,
                                size: 60,
                              )
                            : null,
                      ),
                    ),
                    const CircleAvatar(
                      radius: 16,
                      backgroundColor: Colors.white,
                      child: Icon(Icons.edit,
                          color: Colors.black, size: 16),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Text(
                widget.nombre,
                style: TextStyle(
                    color: getTextColor(context),
                    fontSize: 28,
                    fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 25),

              // Switch Modo Oscuro
              ValueListenableBuilder<bool>(
                valueListenable: isDarkModeNotifier,
                builder: (context, isDark, _) {
                  return Container(
                    width: 220,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 2),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withOpacity(0.05)
                          : Colors.grey.shade200,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            const SizedBox(width: 5),
                            Icon(
                                isDark
                                    ? Icons.dark_mode
                                    : Icons.light_mode,
                                color: const Color(0xFF4DB6AC)),
                            const SizedBox(width: 10),
                            Text("Modo Oscuro",
                                style: TextStyle(
                                    color: getTextColor(context),
                                    fontSize: 14)),
                          ],
                        ),
                        Switch(
                          value: isDark,
                          activeColor: const Color(0xFF4DB6AC),
                          onChanged: (val) async {
                            isDarkModeNotifier.value = val;
                            final prefs =
                                await SharedPreferences.getInstance();
                            await prefs.setBool('isDarkMode', val);
                          },
                        ),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 15),

              // ── Switch Modo Administrador (solo si la cuenta es admin) ──
              ValueListenableBuilder<bool>(
                valueListenable: esAdminNotifier,
                builder: (context, esAdmin, _) {
                  if (!esAdmin) return const SizedBox.shrink();
                  return Column(
                    children: [
                      ValueListenableBuilder<bool>(
                        valueListenable: modoAdminNotifier,
                        builder: (context, modoAdmin, _) {
                          return Container(
                            width: 220,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 2),
                            decoration: BoxDecoration(
                              color: modoAdmin
                                  ? const Color(0xFF4DB6AC).withOpacity(0.15)
                                  : (Theme.of(context).brightness ==
                                          Brightness.dark
                                      ? Colors.white.withOpacity(0.05)
                                      : Colors.grey.shade200),
                              borderRadius: BorderRadius.circular(18),
                              border: modoAdmin
                                  ? Border.all(
                                      color: const Color(0xFF4DB6AC),
                                      width: 1)
                                  : null,
                            ),
                            child: Row(
                              mainAxisAlignment:
                                  MainAxisAlignment.spaceBetween,
                              children: [
                                Row(
                                  children: [
                                    const SizedBox(width: 5),
                                    const Icon(
                                        Icons.admin_panel_settings,
                                        color: Color(0xFF4DB6AC)),
                                    const SizedBox(width: 10),
                                    Text("Modo Administrador",
                                        style: TextStyle(
                                            color: getTextColor(context),
                                            fontSize: 14)),
                                  ],
                                ),
                                Switch(
                                  value: modoAdmin,
                                  activeColor: const Color(0xFF4DB6AC),
                                  onChanged: (val) async {
                                    modoAdminNotifier.value = val;
                                    final prefs = await SharedPreferences
                                        .getInstance();
                                    await prefs.setBool('modoAdmin', val);
                                  },
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 15),
                    ],
                  );
                },
              ),

              SizedBox(
                width: 220,
                height: 50,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    side:
                        const BorderSide(color: Color(0xFF4DB6AC)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18)),
                  ),
                  onPressed: _dialogoCambiarContrasena,
                  icon: const Icon(Icons.lock_reset,
                      color: Color(0xFF4DB6AC)),
                  label: const Text('Contraseña',
                      style: TextStyle(
                          color: Color(0xFF4DB6AC), fontSize: 16)),
                ),
              ),
              const SizedBox(height: 15),

              // ── Cerrar sesión con Firebase ──
              SizedBox(
                width: 220,
                height: 50,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18)),
                  ),
                  onPressed: () async {
                    await FirebaseAuth.instance.signOut();
                    esAdminNotifier.value = false;
                    modoAdminNotifier.value = false;
                    // Limpia el perfil en memoria para que la próxima cuenta
                    // que loguee en este dispositivo no herede foto/ícono.
                    perfilNotifier.value = DatosPerfil(
                        usaAvatar: true, iconoCode: Icons.person.codePoint);
                    if (!context.mounted) return;
                    Navigator.pushAndRemoveUntil(
                      context,
                      PageRouteBuilder(
                        transitionDuration:
                            const Duration(milliseconds: 400),
                        pageBuilder: (_, __, ___) => const AuthPage(),
                        transitionsBuilder: (_, anim, __, child) =>
                            FadeTransition(
                                opacity: anim, child: child),
                      ),
                      (route) => false,
                    );
                  },
                  icon: const Icon(Icons.logout, color: Colors.white),
                  label: const Text(
                    'Cerrar sesión',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
//  WIDGETS Y FUNCIONES REUTILIZABLES ADAPTATIVAS
// ─────────────────────────────────────────────
Color getTextColor(BuildContext context) {
  return Theme.of(context).brightness == Brightness.dark
      ? Colors.white
      : Colors.black87;
}

Color getTextColorSecondary(BuildContext context) {
  return Theme.of(context).brightness == Brightness.dark
      ? Colors.white70
      : Colors.black54;
}

class Background extends StatelessWidget {
  final Widget child;
  const Background({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    bool isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? [
                  const Color(0xFF0B1020),
                  const Color(0xFF101623),
                  const Color(0xFF1F4E5F),
                ]
              : [
                  const Color(0xFFE0EAFC),
                  const Color(0xFFCFDEF3),
                ],
        ),
      ),
      child: child,
    );
  }
}

class TitleText extends StatelessWidget {
  final String text;
  const TitleText(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: TextStyle(
            color: getTextColor(context),
            fontSize: 34,
            fontWeight: FontWeight.bold),
      );
}

class SensorButton extends StatelessWidget {
  final String title;
  final IconData icon;
  final VoidCallback onTap;
  const SensorButton(
      {super.key,
      required this.title,
      required this.icon,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(28),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(25),
        decoration: futuristicBox(context),
        child: Row(
          children: [
            Icon(icon, color: const Color(0xFF4DB6AC), size: 45),
            const SizedBox(width: 20),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                    color: getTextColor(context),
                    fontSize: 24,
                    fontWeight: FontWeight.bold),
              ),
            ),
            Icon(Icons.arrow_forward_ios,
                color: getTextColorSecondary(context)),
          ],
        ),
      ),
    );
  }
}

class SensorText extends StatelessWidget {
  final String axis;
  final double value;
  const SensorText(this.axis, this.value, {super.key});

  @override
  Widget build(BuildContext context) => Text(
        '$axis: ${value.toStringAsFixed(2)}',
        style: TextStyle(color: getTextColor(context), fontSize: 28),
      );
}

// ─────────────────────────────────────────────
//  HELPERS DE UI
// ─────────────────────────────────────────────
Widget _botonPrimario(String label, VoidCallback onPressed) => SizedBox(
      width: double.infinity,
      height: 58,
      child: ElevatedButton(
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFF4DB6AC),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18)),
        ),
        onPressed: onPressed,
        child: Text(
          label,
          style: const TextStyle(
              fontSize: 20,
              color: Colors.black,
              fontWeight: FontWeight.bold),
        ),
      ),
    );

Widget _botonSecundario(String label, VoidCallback onPressed) => SizedBox(
      width: double.infinity,
      height: 58,
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          side: const BorderSide(color: Color(0xFF4DB6AC)),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18)),
        ),
        onPressed: onPressed,
        child: Text(
          label,
          style: const TextStyle(
              fontSize: 20,
              color: Color(0xFF4DB6AC),
              fontWeight: FontWeight.bold),
        ),
      ),
    );

Widget _botonIcono(
        IconData icon, String label, VoidCallback onPressed) =>
    SizedBox(
      width: 220,
      height: 50,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFF4DB6AC),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18)),
        ),
        onPressed: onPressed,
        icon: Icon(icon, color: Colors.black),
        label: Text(
          label,
          style: const TextStyle(
              color: Colors.black,
              fontSize: 16,
              fontWeight: FontWeight.bold),
        ),
      ),
    );

Widget _campoTexto(
  BuildContext context,
  TextEditingController ctrl,
  String hint, {
  TextInputType? teclado,
}) =>
    TextField(
      controller: ctrl,
      style: TextStyle(color: getTextColor(context)),
      keyboardType: teclado,
      decoration: inputDecoration(context, hint),
    );

Widget _campoPassword(
  BuildContext context,
  TextEditingController ctrl,
  String hint, {
  required bool ocultar,
  required VoidCallback toggle,
}) =>
    TextField(
      controller: ctrl,
      obscureText: ocultar,
      style: TextStyle(color: getTextColor(context)),
      decoration: inputDecoration(context, hint).copyWith(
        suffixIcon: IconButton(
          icon: Icon(
            ocultar ? Icons.visibility_off : Icons.visibility,
            color: getTextColorSecondary(context),
          ),
          onPressed: toggle,
        ),
      ),
    );

Widget _campoPasswordSimple(BuildContext context,
        TextEditingController ctrl, String hint) =>
    TextField(
      controller: ctrl,
      obscureText: true,
      style: TextStyle(color: getTextColor(context)),
      decoration: inputDecoration(context, hint),
    );

BoxDecoration futuristicBox(BuildContext context) {
  bool isDark = Theme.of(context).brightness == Brightness.dark;
  return BoxDecoration(
    borderRadius: BorderRadius.circular(28),
    color: isDark ? null : Colors.white,
    gradient: isDark
        ? LinearGradient(
            colors: [
              Colors.white.withOpacity(0.08),
              Colors.white.withOpacity(0.03),
            ],
          )
        : null,
    border: Border.all(
        color: isDark ? Colors.white10 : Colors.grey.shade300),
    boxShadow: [
      BoxShadow(
        color: isDark
            ? const Color(0xFF4DB6AC).withOpacity(0.15)
            : Colors.black.withOpacity(0.05),
        blurRadius: 20,
        spreadRadius: 1,
      ),
    ],
  );
}

InputDecoration inputDecoration(BuildContext context, String texto) {
  bool isDark = Theme.of(context).brightness == Brightness.dark;
  return InputDecoration(
    hintText: texto,
    hintStyle:
        TextStyle(color: isDark ? Colors.white54 : Colors.black54),
    filled: true,
    fillColor: isDark
        ? Colors.white.withOpacity(0.05)
        : Colors.grey.shade100,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(20),
      borderSide: BorderSide.none,
    ),
  );
}