import 'dart:io';
import 'package:dio/dio.dart';

class AbsenService {
  // Ganti IP sesuai jaringan laptop Anda, atau 'http://10.0.2.2:5000/absen' jika pakai emulator Android
  final String baseUrl = "http://10.0.2.2:5000/absen";

  // Memasukkan pengaturan timeout langsung ke dalam BaseOptions Dio
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 120),
      receiveTimeout: const Duration(seconds: 120),
    ),
  );

  // Perbaikan penulisan tipe data Future
  Future<dynamic> kirimAbsenWajah(File imageFile) async {
    try {
      String fileName = imageFile.path.split('/').last;
      
      FormData formData = FormData.fromMap({
        "image": await MultipartFile.fromFile(imageFile.path, filename: fileName),
      });

      // Method post tidak lagi memerlukan Options() untuk timeout
      Response response = await _dio.post(
        baseUrl,
        data: formData,
      );

      return response.data;
    } catch (e) {
      throw Exception("Koneksi Gagal: $e");
    }
  }
}