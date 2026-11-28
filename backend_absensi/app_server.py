import os
import cv2
import numpy as np
import traceback
from flask import Flask, request, jsonify
from deepface import DeepFace

app = Flask(__name__)

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
DB_PATH = os.path.join(BASE_DIR, "database_wajah")

# Disesuaikan untuk VGG-Face + cosine (standar DeepFace terbaru adalah 0.68)
THRESHOLD = 0.60

def perbaiki_pencahayaan(frame):
    # Mengubah ke ruang warna LAB dan menerapkan CLAHE pada channel pencahayaan (L)
    lab = cv2.cvtColor(frame, cv2.COLOR_BGR2LAB)
    l, a, b = cv2.split(lab)
    clahe = cv2.createCLAHE(clipLimit=2.0, tileGridSize=(8, 8))
    l_clahe = clahe.apply(l)
    merged = cv2.merge((l_clahe, a, b))
    return cv2.cvtColor(merged, cv2.COLOR_LAB2BGR)

@app.route('/absen', methods=['POST'])
def proses_absen():
    if 'image' not in request.files:
        return jsonify({"status": "error", "message": "Tidak ada file gambar."}), 400

    file = request.files['image']
    npimg = np.frombuffer(file.read(), np.uint8)
    frame = cv2.imdecode(npimg, cv2.IMREAD_COLOR)

    try:
        if not os.path.exists(DB_PATH):
            return jsonify({"status": "gagal", "pesan": "Folder database tidak ditemukan!"}), 500

        # Perbaiki kontras & pencahayaan gambar dari webcam
        frame_terang = perbaiki_pencahayaan(frame)

        dfs = DeepFace.find(
            img_path=frame_terang,
            db_path=DB_PATH,
            model_name="VGG-Face",
            detector_backend="mtcnn",
            distance_metric="cosine",
            enforce_detection=False
        )
        # Tolak jika DeepFace menemukan lebih dari 1 wajah dalam foto kiriman
        if len(dfs) > 1:
            print(f"[WARNING] Terdeteksi {len(dfs)} wajah dalam foto. Absensi ditolak.")
            return jsonify({
                "status": "gagal",
                "pesan": f"Terdeteksi {len(dfs)} wajah di kamera. Pastikan hanya Anda sendiri di depan layar."
            })

        if len(dfs) > 0 and not dfs[0].empty:
            df = dfs[0]
            jarak = float(df['distance'][0])
            kandidat = os.path.basename(df['identity'][0])
            print(f"[INFO] Kandidat terdekat: {kandidat} | Jarak: {jarak:.4f} (Batas: {THRESHOLD})")

            if jarak <= THRESHOLD:
                nama_file = kandidat.split('.')[0]
                nama_user = nama_file.split('_')[0]
                return jsonify({"status": "berhasil", "nama": nama_user, "score": jarak})
            else:
                return jsonify({
                    "status": "gagal",
                    "pesan": f"Wajah kurang mirip (skor: {jarak:.2f}, butuh <= {THRESHOLD}). Pastikan cahaya cukup & hadap depan."
                })

        print("[INFO] Tidak ada wajah yang cocok ditemukan di database.")
        return jsonify({"status": "gagal", "pesan": "Wajah tidak terdeteksi atau belum terdaftar."})

    except Exception as e:
        print("\n=== TERJADI ERROR DI DEEPFACE ===")
        traceback.print_exc()
        print("=================================\n")
        return jsonify({"status": "error", "message": str(e)}), 500

if __name__ == '__main__':
    app.run(host='0.0.0.0', port=5000, debug=True)