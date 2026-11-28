import 'package:flutter/material.dart';

import 'camera_page.dart';

void main() {
  runApp(const ProCameraApp());
}

class ProCameraApp extends StatelessWidget {
  const ProCameraApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pro Camera',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: const CameraPage(),
    );
  }
}
