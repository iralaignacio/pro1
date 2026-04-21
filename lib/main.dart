import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart'; // Importante para la inicialización
import 'product_details_page.dart';
import 'firebase_options.dart'; // El archivo con la "U" que mencionamos

void main() async {
  // 1. Asegura que los widgets de Flutter estén vinculados antes de iniciar Firebase
  WidgetsFlutterBinding.ensureInitialized();
  
  // 2. Inicializa Firebase usando la configuración automática del archivo .dart
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  
  // 3. Arranca la aplicación
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: ProductDetailsPageWidget(),
    );
  }
}
