import 'package:flutter/material.dart';
import 'ui/absen_page.dart'; // Pastikan path folder 'ui' sesuai dengan struktur Anda

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Absensi Wajah AI',
      theme: ThemeData(
        primarySwatch: Colors.blue,
      ),
      home: AbsenLivePage(), // Menjadikan halaman absen sebagai halaman utama
      debugShowCheckedModeBanner: false,
    );
  }
}