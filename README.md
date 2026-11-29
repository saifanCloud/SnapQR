<div align="center">

  <img src="assets/logo.png" alt="SnapQR Logo" width="100" height="100" style="border-radius: 50%;" />

  # SnapQR

  A minimalist QR code scanner built with Flutter.

  [![Flutter](https://img.shields.io/badge/Flutter-%2302569B.svg?style=flat-square&logo=Flutter&logoColor=white)](https://flutter.dev)
  [![Dart](https://img.shields.io/badge/Dart-%230175C2.svg?style=flat-square&logo=dart&logoColor=white)](https://dart.dev)
  [![Platform](https://img.shields.io/badge/Platform-Android-black?style=flat-square)](https://flutter.dev)

</div>

---

SnapQR is a clean, distraction-free QR code scanner for Android. Scan with the camera or pick from your gallery — no clutter, no ads.

## Features

- **Camera scanner** — real-time scanning with torch and zoom support
- **Gallery scan** — pick any photo and crop to isolate the QR code
- **Smart history** — keeps your last 5 scans, searchable by title or URL
- **Link preview** — safely inspect links before opening them
- **Dark / Light mode** — monochrome noir or minimalist light, your choice

## Stack

- Flutter · Dart
- `mobile_scanner` — camera stream
- `zxing2` + `image` — image-based QR decoding
- `shared_preferences` — local persistence

## Getting Started

```bash
git clone https://github.com/saifanCloud/SnapQR.git
cd SnapQR
flutter pub get
flutter run
```

---

<div align="center">
  <sub>© SnapQR · awan & 云剑</sub>
</div>
