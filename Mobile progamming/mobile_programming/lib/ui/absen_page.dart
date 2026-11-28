import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import '../service/absen_service.dart';

class AbsenLivePage extends StatefulWidget {
  const AbsenLivePage({super.key});

  @override
  State<AbsenLivePage> createState() => _AbsenLivePageState();
}

class _AbsenLivePageState extends State<AbsenLivePage> {
  CameraController? _cameraController;
  final FaceDetector _faceDetector = FaceDetector(
    options: FaceDetectorOptions(
      enableContours: true,
      enableLandmarks: true,
      enableClassification: true,
      enableTracking: true,
      performanceMode: FaceDetectorMode.accurate,
    ),
  );

  bool _isBusy = false;
  bool _isVerifying = false;

  String _pesanInstruksi = "Mempersiapkan Kamera...";
  Color _warnaBingkai = Colors.amber;

  // Liveness & Face Lock Logic
  List<String> _tantangan = [];
  int _tahapSekarang = 0;
  bool _tungguTengah = true;
  bool _siapJepret = false;
  int? _lockedTrackingId;
  Offset? _lastFaceCenter;
  DateTime? _blokirAksesorisSampai;

  // Counter penstabil frame (debounce)
  int _frameHilangWajah = 0;
  int _frameBanyakWajah = 0;
  int _frameAksesoris = 0;
  int _frameLurusValid = 0;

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
    final frontCamera = cameras.firstWhere(
      (cam) => cam.lensDirection == CameraLensDirection.front,
    );

    _cameraController = CameraController(
      frontCamera,
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup: Platform.isAndroid
          ? ImageFormatGroup.nv21
          : ImageFormatGroup.bgra8888,
    );

    await _cameraController!.initialize();
    if (!mounted) return;

    setState(() {
      _pesanInstruksi = "Posisikan wajah Anda di tengah layar";
      _warnaBingkai = Colors.amber;
    });

    _cameraController!.startImageStream((CameraImage image) {
      if (!_isBusy && !_isVerifying) {
        _isBusy = true;
        _prosesFrame(image);
      }
    });
  }

  /// Menyaring kotak wajah palsu/bertumpuk pada wajah yang sama dan noise latar belakang
  List<Face> _saringWajahValid(List<Face> rawFaces, double uprightWidth) {
    // 1. Abaikan objek terlalu kecil di latar belakang (< 24% lebar layar)
    final kandidat = rawFaces
        .where((f) => f.boundingBox.width >= uprightWidth * 0.24)
        .toList();

    if (kandidat.length <= 1) return kandidat;

    // 2. Urutkan dari kotak wajah terbesar (wajah utama) ke terkecil
    kandidat.sort(
      (a, b) => (b.boundingBox.width * b.boundingBox.height)
          .compareTo(a.boundingBox.width * a.boundingBox.height),
    );

    final List<Face> hasilValid = [kandidat.first];
    final Rect kotakUtama = kandidat.first.boundingBox;

    for (int i = 1; i < kandidat.length; i++) {
      final Rect kotakLain = kandidat[i].boundingBox;

      // Abaikan jika kotak kedua jauh lebih kecil dari wajah utama (noise dinding/bayangan)
      if (kotakLain.width < kotakUtama.width * 0.55) continue;

      // Abaikan jika kotak kedua bertumpuk (> 30%) di atas wajah utama (deteksi ganda 1 orang)
      final Rect irisan = kotakUtama.intersect(kotakLain);
      if (irisan.width > 0 && irisan.height > 0) {
        final double luasIrisan = irisan.width * irisan.height;
        final double luasKotakLain = kotakLain.width * kotakLain.height;
        if (luasIrisan / luasKotakLain > 0.30) continue;
      }

      hasilValid.add(kandidat[i]);
    }

    return hasilValid;
  }

  Future<void> _prosesFrame(CameraImage image) async {
    try {
      if (_cameraController == null) return;
      final sensorOrientation = _cameraController!.description.sensorOrientation;
      final rotation = InputImageRotationValue.fromRawValue(sensorOrientation);
      if (rotation == null) return;

      final inputImage = _konversiCameraImage(image, rotation);
      if (inputImage == null) return;

      final List<Face> rawFaces = await _faceDetector.processImage(inputImage);

      final bool isPortraitSensor = rotation == InputImageRotation.rotation90deg ||
          rotation == InputImageRotation.rotation270deg;
      final double uprightWidth =
          isPortraitSensor ? image.height.toDouble() : image.width.toDouble();

      final List<Face> faces = _saringWajahValid(rawFaces, uprightWidth);

      // 1. Validasi jumlah wajah dengan toleransi gerakan cepat
      if (faces.isEmpty) {
        _frameBanyakWajah = 0;
        _frameAksesoris = 0;
        _frameHilangWajah++;
        // Beri toleransi 4 frame hilang sesaat ketika menoleh cepat
        if (_frameHilangWajah >= 4) {
          _resetLiveness("Wajah tidak terdeteksi. Posisikan di tengah.", Colors.red);
        }
        return;
      } else {
        _frameHilangWajah = 0;
      }

      if (faces.length > 1) {
        _frameBanyakWajah++;
        // Wajib terdeteksi 2 wajah nyata selama 5 frame berturut-turut
        if (_frameBanyakWajah >= 5) {
          _resetLiveness(
            "Terdeteksi ${faces.length} wajah! Pastikan hanya 1 orang di kamera.",
            Colors.red,
          );
        }
        return;
      } else {
        _frameBanyakWajah = 0;
      }

      final Face face = faces.first;
      final Offset currentCenter = face.boundingBox.center;

      // 2. Kunci identitas wajah (trackingId + kontinuitas posisi agar tidak reset saat blur menoleh)
      if (_lockedTrackingId == null) {
        _lockedTrackingId = face.trackingId;
        _lastFaceCenter = currentCenter;
      } else if (face.trackingId != _lockedTrackingId) {
        final double perpindahan = _lastFaceCenter != null
            ? (currentCenter - _lastFaceCenter!).distance
            : 0.0;

        // Jika posisi wajah masih di area yang sama (< 35% lebar layar), itu orang yang sama setelah blur
        if (perpindahan < uprightWidth * 0.35) {
          _lockedTrackingId = face.trackingId;
          _lastFaceCenter = currentCenter;
        } else {
          _buatTantanganAcak();
          _resetLiveness("Wajah berganti! Ulangi dari tahap 1.", Colors.red);
          return;
        }
      } else {
        _lastFaceCenter = currentCenter;
      }

      final double yaw = face.headEulerAngleY ?? 0.0;
      final double pitch = face.headEulerAngleX ?? 0.0;
      final bool isTengah = (yaw > -14 && yaw < 14) && (pitch > -12 && pitch < 14);
      final bool isLurusStabil = (yaw > -10 && yaw < 10) && (pitch > -8 && pitch < 12);

      // 3. Validasi aksesoris HANYA saat kepala benar-benar lurus stabil
      if (isLurusStabil) {
        final bool adaAksesoris =
            _terdeteksiKacamataHitam(image, face, rotation) ||
            _terdeteksiPenghalangAlis(face) ||
            _terdeteksiMasker(image, face, rotation);

        if (adaAksesoris) {
          _frameAksesoris++;
          _frameLurusValid = 0;
          if (_frameAksesoris >= 4) {
            _blokirAksesorisSampai =
                DateTime.now().add(const Duration(milliseconds: 1500));
            _resetLiveness(
              "Harap lepas aksesoris wajah (masker / kacamata hitam / topi)!",
              Colors.red,
            );
          }
          return;
        } else {
          _frameAksesoris = 0;
        }
      } else {
        _frameAksesoris = 0;
      }

      if (_blokirAksesorisSampai != null &&
          DateTime.now().isBefore(_blokirAksesorisSampai!)) {
        return;
      }

      _evaluasiLiveness(yaw, pitch, isTengah);
    } catch (e) {
      debugPrint("Error deteksi wajah: $e");
    } finally {
      _isBusy = false;
    }
  }

  List<int>? _konversiKeRaw(
    double rotX,
    double rotY,
    int width,
    int height,
    InputImageRotation rotation,
  ) {
    int rawX;
    int rawY;
    switch (rotation) {
      case InputImageRotation.rotation90deg:
        rawX = rotY.round();
        rawY = height - 1 - rotX.round();
        break;
      case InputImageRotation.rotation180deg:
        rawX = width - 1 - rotX.round();
        rawY = height - 1 - rotY.round();
        break;
      case InputImageRotation.rotation270deg:
        rawX = width - 1 - rotY.round();
        rawY = rotX.round();
        break;
      case InputImageRotation.rotation0deg:
        rawX = rotX.round();
        rawY = rotY.round();
        break;
    }
    if (rawX < 0 || rawX >= width || rawY < 0 || rawY >= height) return null;
    return [rawX, rawY];
  }

  int? _ambilY(
    CameraImage image,
    double rotX,
    double rotY,
    InputImageRotation rotation,
  ) {
    if (!Platform.isAndroid || image.planes.isEmpty) return null;
    final Uint8List bytes = image.planes[0].bytes;
    final int rowStride = image.planes[0].bytesPerRow;
    final int yPlaneSize = rowStride * image.height;
    final raw = _konversiKeRaw(rotX, rotY, image.width, image.height, rotation);
    if (raw == null) return null;
    final int yIndex = raw[1] * rowStride + raw[0];
    if (yIndex >= yPlaneSize) return null;
    return bytes[yIndex];
  }

  List<int>? _ambilUV(
    CameraImage image,
    double rotX,
    double rotY,
    InputImageRotation rotation,
  ) {
    if (!Platform.isAndroid || image.planes.isEmpty) return null;
    final Uint8List bytes = image.planes[0].bytes;
    final int rowStride = image.planes[0].bytesPerRow;
    final int yPlaneSize = rowStride * image.height;
    final raw = _konversiKeRaw(rotX, rotY, image.width, image.height, rotation);
    if (raw == null) return null;
    final int uvIndex =
        yPlaneSize + (raw[1] ~/ 2) * rowStride + (raw[0] ~/ 2) * 2;
    if (uvIndex + 1 >= bytes.length) return null;
    return [bytes[uvIndex + 1], bytes[uvIndex]]; // [U, V]
  }

  bool _terdeteksiPenghalangAlis(Face face) {
    final alisKiri = face.contours[FaceContourType.leftEyebrowTop];
    final alisKanan = face.contours[FaceContourType.rightEyebrowTop];
    return alisKiri == null ||
        alisKanan == null ||
        alisKiri.points.isEmpty ||
        alisKanan.points.isEmpty;
  }

  bool _terdeteksiKacamataHitam(
    CameraImage image,
    Face face,
    InputImageRotation rotation,
  ) {
    final mataKiri = face.landmarks[FaceLandmarkType.leftEye];
    final mataKanan = face.landmarks[FaceLandmarkType.rightEye];
    final double? mataKiriProb = face.leftEyeOpenProbability;
    final double? mataKananProb = face.rightEyeOpenProbability;

    if (mataKiri == null ||
        mataKanan == null ||
        mataKiriProb == null ||
        mataKananProb == null ||
        (mataKiriProb < 0.25 && mataKananProb < 0.25)) {
      return true;
    }

    if (!Platform.isAndroid || image.planes.isEmpty) return false;

    final box = face.boundingBox;
    final double rX = box.width * 0.08;
    final double rY = box.height * 0.04;

    List<int> sampelMata = [];
    for (final titikMata in [mataKiri.position, mataKanan.position]) {
      for (int dx = -2; dx <= 2; dx++) {
        for (int dy = -1; dy <= 1; dy++) {
          final int? yVal = _ambilY(
            image,
            titikMata.x.toDouble() + (dx / 2.0) * rX,
            titikMata.y.toDouble() + (dy / 1.0) * rY,
            rotation,
          );
          if (yVal != null) sampelMata.add(yVal);
        }
      }
    }

    final int? yPipiKiri = _ambilY(
      image,
      box.left + box.width * 0.26,
      box.top + box.height * 0.56,
      rotation,
    );
    final int? yPipiKanan = _ambilY(
      image,
      box.left + box.width * 0.74,
      box.top + box.height * 0.56,
      rotation,
    );

    if (sampelMata.length >= 10 && yPipiKiri != null && yPipiKanan != null) {
      sampelMata.sort();
      final int medianMata = sampelMata[sampelMata.length ~/ 2];
      final double rataPipi = (yPipiKiri + yPipiKanan) / 2.0;

      if (medianMata < 52 && (rataPipi - medianMata) > 26.0) {
        return true;
      }
    }

    return false;
  }

  bool _terdeteksiMasker(
    CameraImage image,
    Face face,
    InputImageRotation rotation,
  ) {
    final bibirBawah = face.landmarks[FaceLandmarkType.bottomMouth];
    final bibirKiri = face.landmarks[FaceLandmarkType.leftMouth];
    final bibirKanan = face.landmarks[FaceLandmarkType.rightMouth];
    final hidung = face.landmarks[FaceLandmarkType.noseBase];
    final konturBibirAtas = face.contours[FaceContourType.upperLipTop];
    final konturBibirBawah = face.contours[FaceContourType.lowerLipBottom];

    if (bibirBawah == null ||
        bibirKiri == null ||
        bibirKanan == null ||
        hidung == null ||
        konturBibirAtas == null ||
        konturBibirBawah == null ||
        konturBibirAtas.points.isEmpty ||
        konturBibirBawah.points.isEmpty) {
      return true;
    }

    if (!Platform.isAndroid || image.planes.isEmpty) return false;

    final box = face.boundingBox;
    final double xPipiKiri = box.left + box.width * 0.26;
    final double xPipiKanan = box.left + box.width * 0.74;
    final double yPipi = box.top + box.height * 0.54;

    final uvPipiKiri = _ambilUV(image, xPipiKiri, yPipi, rotation);
    final uvPipiKanan = _ambilUV(image, xPipiKanan, yPipi, rotation);
    final uvHidung = _ambilUV(
      image,
      hidung.position.x.toDouble(),
      hidung.position.y.toDouble(),
      rotation,
    );
    final uvMulut = _ambilUV(
      image,
      bibirBawah.position.x.toDouble(),
      bibirBawah.position.y.toDouble(),
      rotation,
    );

    if (uvPipiKiri == null ||
        uvPipiKanan == null ||
        uvHidung == null ||
        uvMulut == null) {
      return false;
    }

    final double uKulit = (uvPipiKiri[0] + uvPipiKanan[0]) / 2.0;
    final double vKulit = (uvPipiKiri[1] + uvPipiKanan[1]) / 2.0;
    final double uBawah = (uvHidung[0] + uvMulut[0]) / 2.0;
    final double vBawah = (uvHidung[1] + uvMulut[1]) / 2.0;

    final double jarakWarna =
        sqrt(pow(uKulit - uBawah, 2) + pow(vKulit - vBawah, 2));
    final double penurunanRonaKulit = (vKulit - uKulit) - (vBawah - uBawah);
    final bool bedaWarna = jarakWarna > 11.5 || penurunanRonaKulit > 10.0;

    final int? yPipiKiri = _ambilY(image, xPipiKiri, yPipi, rotation);
    final int? yPipiKanan = _ambilY(image, xPipiKanan, yPipi, rotation);
    final int? yMulut = _ambilY(
      image,
      bibirBawah.position.x.toDouble(),
      bibirBawah.position.y.toDouble(),
      rotation,
    );

    bool maskerSenadaKulit = false;
    if (yPipiKiri != null && yPipiKanan != null && yMulut != null) {
      final double rataYPipi = (yPipiKiri + yPipiKanan) / 2.0;
      final double selisihMerahBibir = uvMulut[1] - vKulit;
      final double selisihGelapBibir = rataYPipi - yMulut;
      if (selisihMerahBibir < 1.5 && selisihGelapBibir < 16.0) {
        maskerSenadaKulit = true;
      }
    }

    return bedaWarna || maskerSenadaKulit;
  }

  void _evaluasiLiveness(
    double yaw,
    double pitch,
    bool isTengah,
  ) {
    bool isKiri = yaw > 35;
    bool isKanan = yaw < -35;
    bool isBawah = pitch < -20;

    if (_siapJepret) {
      if (isTengah) {
        _frameLurusValid++;
        if (_frameLurusValid >= 5) {
          _siapJepret = false;
          _tahapSekarang = 0;
          _frameLurusValid = 0;
          _kunciDanKirimFoto();
        }
      } else {
        _frameLurusValid = 0;
        _perbaruiUI("Gerakan selesai! Hadap lurus ke kamera...", Colors.green);
      }
      return;
    }

    if (_tungguTengah) {
      if (isTengah) {
        _frameLurusValid++;
        if (_frameLurusValid >= 8) {
          _frameLurusValid = 0;
          setState(() => _tungguTengah = false);
        }
      } else {
        _frameLurusValid = 0;
        _perbaruiUI("Tatap lurus ke kamera terlebih dahulu", Colors.amber);
      }
    } else {
      String tantanganAktif = _tantangan[_tahapSekarang];
      _perbaruiUI("Tahap ${_tahapSekarang + 1}/5: $tantanganAktif", Colors.orange);

      if (isKiri || isKanan || isBawah) {
        if ((isKiri && tantanganAktif == "TENGOK KIRI") ||
            (isKanan && tantanganAktif == "TENGOK KANAN") ||
            (isBawah && tantanganAktif == "TENGOK BAWAH")) {
          _tahapSekarang++;
          _tungguTengah = true;
          _frameLurusValid = 0;

          if (_tahapSekarang >= 5) {
            _siapJepret = true;
            _perbaruiUI("Gerakan selesai! Hadap lurus ke kamera...", Colors.green);
          }
        } else {
          _buatTantanganAcak();
          _resetLiveness("SALAH GERAKAN! Diulang dari awal", Colors.red);
        }
      }
    }
  }

  Future<void> _kunciDanKirimFoto() async {
    setState(() {
      _isVerifying = true;
      _pesanInstruksi = "Tahan posisi lurus... Memotret & Memverifikasi";
      _warnaBingkai = Colors.green;
    });

    await Future.delayed(const Duration(milliseconds: 600));
    if (!mounted || _cameraController == null) return;

    await _cameraController!.stopImageStream();
    final XFile foto = await _cameraController!.takePicture();

    try {
      AbsenService service = AbsenService();
      var responServer = await service.kirimAbsenWajah(File(foto.path));

      if (responServer['status'] == 'berhasil') {
        _tampilkanDialogHasil(
          "Absen Sukses!",
          "Halo, ${responServer['nama'].toString().toUpperCase()}",
        );
      } else {
        _tampilkanDialogHasil(
          "Gagal",
          responServer['pesan'] ?? "Wajah tidak dikenal",
        );
      }
    } catch (e) {
      _tampilkanDialogHasil("Error Server", e.toString());
    }
  }

  void _resetLiveness(String pesan, Color warna) {
    _tahapSekarang = 0;
    _tungguTengah = true;
    _siapJepret = false;
    _lockedTrackingId = null;
    _lastFaceCenter = null;
    _frameLurusValid = 0;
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

  InputImage? _konversiCameraImage(
    CameraImage image,
    InputImageRotation rotation,
  ) {
    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    if (format == null ||
        (Platform.isAndroid && format != InputImageFormat.nv21)) {
      return null;
    }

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
            onPressed: () async {
              Navigator.pop(ctx);
              await _cameraController?.dispose();
              _cameraController = null;
              if (!mounted) return;
              setState(() {
                _isVerifying = false;
                _tahapSekarang = 0;
                _tungguTengah = true;
                _siapJepret = false;
                _lockedTrackingId = null;
                _lastFaceCenter = null;
                _frameHilangWajah = 0;
                _frameBanyakWajah = 0;
                _frameAksesoris = 0;
                _frameLurusValid = 0;
                _buatTantanganAcak();
              });
              _inisialisasiKamera();
            },
            child: const Text("Ulangi"),
          ),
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
      appBar: AppBar(title: const Text("Absen Wajah Cerdas (ML Kit)")),
      body: _cameraController == null || !_cameraController!.value.isInitialized
          ? const Center(child: CircularProgressIndicator())
          : Stack(
              fit: StackFit.expand,
              children: [
                CameraPreview(_cameraController!),
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 20,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xE6FFFFFF),
                        border: Border.all(color: _warnaBingkai, width: 2.5),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        _pesanInstruksi,
                        style: const TextStyle(
                          color: Colors.black87,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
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
                    color: const Color(0x99000000),
                    child: const Center(child: CircularProgressIndicator()),
                  ),
              ],
            ),
    );
  }
}