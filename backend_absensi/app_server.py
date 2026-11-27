import os
import cv2
import numpy as np
import traceback  # Tambahan wajib untuk melacak error tersembunyi
from flask import Flask, request, jsonify
from deepface import DeepFace

app = Flask(__name__)

# PERBAIKAN: Lokasi folder database dikembalikan ke backend_absensi
# DB_PATH = r"C:\Users\Thinkpad X13\Documents\Coding\backend_absensi\database_wajah"
# Otomatis mengarah ke folder database_wajah di dalam backend_absensi
BASE_DIR = os.path.dirname(os.path.abspath(__file__))
DB_PATH = os.path.join(BASE_DIR, "database_wajah")
THRESHOLD = 0.40

@app.route('/absen', methods=['POST'])
def proses_absen():
    if 'image' not in request.files:
        return jsonify({"status": "error", "message": "Tidak ada file gambar."}), 400

    file = request.files['image']
    npimg = np.frombuffer(file.read(), np.uint8)
    frame = cv2.imdecode(npimg, cv2.IMREAD_COLOR)

    try:
        # Cek apakah folder database benar-benar ada
        if not os.path.exists(DB_PATH):
            print(f"\n[ERROR FATAL] Folder database tidak ditemukan di:\n{DB_PATH}\n")
            return jsonify({"status": "gagal", "pesan": "Folder database tidak ditemukan!"}), 500

        # Langsung proses verifikasi wajah ke database
        dfs = DeepFace.find(
            img_path=frame, 
            db_path=DB_PATH, 
            model_name="VGG-Face", 
            detector_backend="mtcnn", 
            distance_metric="cosine",
            enforce_detection=False
        )
        
        if len(dfs) > 0 and not dfs[0].empty:
            df = dfs[0]
            jarak = float(df['distance'][0])
            if jarak <= THRESHOLD:
                nama_file = os.path.basename(df['identity'][0]).split('.')[0]
                nama_user = nama_file.split('_')[0]
                return jsonify({"status": "berhasil", "nama": nama_user, "score": jarak})
        
        return jsonify({"status": "gagal", "pesan": "Orang tidak terdaftar di database."})
        
    except Exception as e:
        # Menampilkan pesan error asli (warna merah) di terminal VS Code
        print("\n=== TERJADI ERROR DI DEEPFACE ===")
        traceback.print_exc()
        print("=================================\n")
        return jsonify({"status": "error", "message": str(e)}), 500

if __name__ == '__main__':
    app.run(host='0.0.0.0', port=5000, debug=True)