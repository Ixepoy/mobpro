import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import '../service/absen_service.dart'; // Sesuaikan lokasi file service Anda

class AbsenLivePage extends StatefulWidget {
  @override
  _AbsenLivePageState createState() => _AbsenLivePageState();
}

class _AbsenLivePageState extends State<AbsenLivePage> {
  CameraController? _cameraController;
  final FaceDetector _faceDetector = FaceDetector(
    options: FaceDetectorOptions(
      enableContours: true,
      enableLandmarks: true, // Untuk deteksi area mata/bibir
    ),
  );

  bool _isBusy = false;
  bool _isVerifying = false;
  
  String _pesanInstruksi = "Mempersiapkan Kamera...";
  Color _warnaBingkai = Colors.yellow;

  // Liveness Logic
  List<String> _tantangan = [];
  int _tahapSekarang = 0;
  bool _tungguTengah = true;

  @override
  void initState() {
    super.initState();
    _buatTantanganAcak();
    _inisialisasiKamera();
  }

  void _buatTantanganAcak() {
    final gerakan = ["TENGOK KIRI", "TENGOK KANAN", "TENGOK BAWAH"];
    final random = Random();
    _tantangan = List.generate(5, (_) => gerakan[random.nextInt(gerakan.length)]);
  }

  Future<void> _inisialisasiKamera() async {
    final cameras = await availableCameras();
    // Cari kamera depan
    final frontCamera = cameras.firstWhere((cam) => cam.lensDirection == CameraLensDirection.front);

    _cameraController = CameraController(
      frontCamera,
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup: Platform.isAndroid ? ImageFormatGroup.nv21 : ImageFormatGroup.bgra8888,
    );

    await _cameraController!.initialize();
    if (!mounted) return;

    setState(() {
      _pesanInstruksi = "Posisikan wajah Anda di tengah layar";
    });

    // Mulai membaca aliran video (Live Streaming)
    _cameraController!.startImageStream((CameraImage image) {
      if (!_isBusy && !_isVerifying) {
        _isBusy = true;
        _prosesFrame(image);
      }
    });
  }

  Future<void> _prosesFrame(CameraImage image) async {
    try {
      final inputImage = _konversiCameraImage(image);
      if (inputImage == null) return;

      final faces = await _faceDetector.processImage(inputImage);

      if (faces.isEmpty) {
        _resetLiveness("Wajah Tidak Terdeteksi", Colors.red);
      } else if (faces.length > 1) {
        _resetLiveness("Pastikan hanya ada 1 wajah", Colors.red);
      } else {
        final face = faces.first;
        _evaluasiLiveness(face);
      }
    } catch (e) {
      print("Error deteksi wajah: $e");
    } finally {
      _isBusy = false;
    }
  }

  void _evaluasiLiveness(Face face) {
    // 1. Cek Masker (Pendekatan ML Kit: jika probabilitas landmark wajah bagian bawah rusak/tidak ada)
    final bibirBawah = face.landmarks[FaceLandmarkType.bottomMouth];
    if (bibirBawah == null) {
      _perbaruiUI("Harap lepas masker / perjelas wajah!", Colors.red);
      return;
    }

    // Rotasi Kepala (Euler Angles)
    final double yaw = face.headEulerAngleY!;   // Kiri/Kanan
    final double pitch = face.headEulerAngleX!; // Atas/Bawah

    bool isKiri = yaw > 35;
    bool isKanan = yaw < -35;
    bool isBawah = pitch < -20;
    bool isTengah = (yaw > -15 && yaw < 15) && (pitch > -10 && pitch < 15);

    if (_tungguTengah) {
      if (isTengah) {
        setState(() => _tungguTengah = false);
      } else {
        _perbaruiUI("Tatap lurus ke kamera terlebih dahulu", Colors.yellow);
      }
    } else {
      String tantanganAktif = _tantangan[_tahapSekarang];
      _perbaruiUI("Tahap ${_tahapSekarang + 1}/5: $tantanganAktif", Colors.orange);

      if (isKiri || isKanan || isBawah) {
        if ((isKiri && tantanganAktif == "TENGOK KIRI") ||
            (isKanan && tantanganAktif == "TENGOK KANAN") ||
            (isBawah && tantanganAktif == "TENGOK BAWAH")) {
          
          _tahapSekarang++;
          _tungguTengah = true; // Paksa pengguna kembali ke tengah

          if (_tahapSekarang >= 5) {
            _tahapSekarang = 0;
            _kunciDanKirimFoto();
          }
        } else {
          // Salah gerakan, reset dari awal
          _buatTantanganAcak();
          _resetLiveness("SALAH GERAKAN! Diulang dari awal", Colors.red);
        }
      }
    }
  }

  Future<void> _kunciDanKirimFoto() async {
    setState(() {
      _isVerifying = true;
      _pesanInstruksi = "Liveness Berhasil! Memotret & Memverifikasi...";
      _warnaBingkai = Colors.green;
    });

    await _cameraController!.stopImageStream();
    final XFile foto = await _cameraController!.takePicture();

    try {
      AbsenService service = AbsenService();
      var responServer = await service.kirimAbsenWajah(File(foto.path));

      if (responServer['status'] == 'berhasil') {
        _tampilkanDialogHasil("Absen Sukses!", "Halo, ${responServer['nama'].toUpperCase()}");
      } else {
        _tampilkanDialogHasil("Gagal", responServer['pesan'] ?? "Wajah tidak dikenal");
      }
    } catch (e) {
      _tampilkanDialogHasil("Error Server", e.toString());
    }
  }

  void _resetLiveness(String pesan, Color warna) {
    _tahapSekarang = 0;
    _tungguTengah = true;
    _perbaruiUI(pesan, warna);
  }

  void _perbaruiUI(String pesan, Color warna) {
    if (mounted && (_pesanInstruksi != pesan || _warnaBingkai != warna)) {
      setState(() {
        _pesanInstruksi = pesan;
        _warnaBingkai = warna;
      });
    }
  }

  // --- Fungsi Bawaan Wajib: Konversi Format Kamera Flutter ke ML Kit ---
  InputImage? _konversiCameraImage(CameraImage image) {
    final camera = _cameraController!.description;
    final sensorOrientation = camera.sensorOrientation;
    InputImageRotation? rotation = InputImageRotationValue.fromRawValue(sensorOrientation);
    if (rotation == null) return null;

    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    if (format == null || (Platform.isAndroid && format != InputImageFormat.nv21)) return null;

    if (image.planes.isEmpty) return null;

    return InputImage.fromBytes(
      bytes: image.planes[0].bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: image.planes[0].bytesPerRow,
      ),
    );
  }

  void _tampilkanDialogHasil(String judul, String isi) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(judul),
        content: Text(isi),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              setState(() {
                _isVerifying = false;
                _buatTantanganAcak();
              });
              _inisialisasiKamera(); // Nyalakan kamera lagi
            },
            child: Text("Ulangi"),
          )
        ],
      ),
    );
  }

  @override
  void dispose() {
    _cameraController?.dispose();
    _faceDetector.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text("Absen Wajah Cerdas (ML Kit)")),
      body: _cameraController == null || !_cameraController!.value.isInitialized
          ? Center(child: CircularProgressIndicator())
          : Stack(
              fit: StackFit.expand,
              children: [
                CameraPreview(_cameraController!),
                // Overlay Bingkai dan Instruksi
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      margin: EdgeInsets.only(bottom: 20),
                      padding: EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        _pesanInstruksi,
                        style: TextStyle(color: _warnaBingkai, fontSize: 18, fontWeight: FontWeight.bold),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Container(
                      width: 250,
                      height: 300,
                      decoration: BoxDecoration(
                        border: Border.all(color: _warnaBingkai, width: 4),
                        borderRadius: BorderRadius.circular(15),
                      ),
                    ),
                  ],
                ),
                if (_isVerifying)
                  Container(
                    color: Colors.black.withOpacity(0.6),
                    child: Center(child: CircularProgressIndicator()),
                  )
              ],
            ),
    );
  }
}