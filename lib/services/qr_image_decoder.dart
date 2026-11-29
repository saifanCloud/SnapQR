import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:zxing2/qrcode.dart';

class QrImageDecoder {
  /// Decode QR Code from raw image bytes.
  /// Uses a multi-pass pipeline including:
  /// - Anti-Moiré Gaussian smoothing (crucial for photos of computer/laptop screens)
  /// - Quiet zone padding (guarantees white border around finder patterns)
  /// - Edge sharpening & contrast boost
  /// - Anti-blur downsampling & multi-binarization
  static String? decodeBytes(Uint8List bytes) {
    try {
      final img.Image? rawDecoded = img.decodeImage(bytes);
      if (rawDecoded == null) return null;

      // 1. Fix orientation if camera metadata is present
      final img.Image decoded = img.bakeOrientation(rawDecoded);

      // Normalize base image size
      final img.Image base = _normalizeSize(decoded, maxSize: 1000);

      // Run decoding pipeline on base image
      String? result = _runPipeline(base);
      if (result != null) return result;

      // Also run decoding pipeline with white quiet zone padding added
      // (Essential when users crop tightly right up to the QR code's black squares)
      final withQuietZone = _addQuietZone(base, pad: 20);
      result = _runPipeline(withQuietZone);
      if (result != null) return result;

      return null;
    } catch (e) {
      debugPrint('QrImageDecoder error: $e');
      return null;
    }
  }

  static String? _runPipeline(img.Image image) {
    // Pass 1: Raw natural decode (fast path for sharp, clean images)
    String? result = _attemptAllBinarizers(image);
    if (result != null) return result;

    // Pass 2: Anti-Moiré Gaussian Smoothing (radius = 1)
    // Extremely effective for photos of LCD/LED computer monitors where pixel
    // raster lines break the QR pattern
    try {
      final smoothed = img.gaussianBlur(image, radius: 1);
      result = _attemptAllBinarizers(smoothed);
      if (result != null) return result;
    } catch (_) {}

    // Pass 3: Grayscale + Contrast Boost + Smoothing
    // Stretches gray blur to crisp black/white while smoothing moiré lines
    try {
      img.Image highContrast = img.grayscale(image);
      highContrast = img.contrast(highContrast, contrast: 150);
      result = _attemptAllBinarizers(highContrast);
      if (result != null) return result;

      final smoothContrast = img.gaussianBlur(highContrast, radius: 1);
      result = _attemptAllBinarizers(smoothContrast);
      if (result != null) return result;
    } catch (_) {}

    // Pass 4: Anti-Moiré Gaussian Smoothing (radius = 2) for strong raster patterns
    try {
      final smoothed2 = img.gaussianBlur(image, radius: 2);
      result = _attemptAllBinarizers(smoothed2);
      if (result != null) return result;
    } catch (_) {}

    // Pass 5: Edge Sharpening (Laplacian convolution filter)
    try {
      final sharpened = img.convolution(
        image,
        filter: [0, -1, 0, -1, 5, -1, 0, -1, 0],
      );
      result = _attemptAllBinarizers(sharpened);
      if (result != null) return result;
    } catch (_) {}

    // Pass 6: Anti-blur Downsampling
    // For high-res photos with soft blur, downsampling by 0.65x condenses
    // adjacent blurry pixels into sharp, unified modules.
    if (image.width > 350 || image.height > 350) {
      try {
        final downscaled = img.copyResize(
          image,
          width: (image.width * 0.65).round(),
          height: (image.height * 0.65).round(),
          interpolation: img.Interpolation.linear,
        );
        result = _attemptAllBinarizers(downscaled);
        if (result != null) return result;

        // Downscaled + Smooth
        final smoothDown = img.gaussianBlur(downscaled, radius: 1);
        result = _attemptAllBinarizers(smoothDown);
        if (result != null) return result;
      } catch (_) {}
    }

    // Pass 7: Upscaling (for small crops)
    if (image.width < 450 && image.height < 450) {
      try {
        final upscaled = img.copyResize(
          image,
          width: image.width * 2,
          height: image.height * 2,
          interpolation: img.Interpolation.cubic,
        );
        final smoothUp = img.gaussianBlur(upscaled, radius: 1);
        result = _attemptAllBinarizers(smoothUp);
        if (result != null) return result;
      } catch (_) {}
    }

    // Pass 8: Inverted colors (for white QR on dark background)
    try {
      final inverted = img.invert(image);
      result = _attemptAllBinarizers(inverted);
      if (result != null) return result;
    } catch (_) {}

    return null;
  }

  static img.Image _addQuietZone(img.Image src, {required int pad}) {
    try {
      final dst = img.Image(
        width: src.width + (pad * 2),
        height: src.height + (pad * 2),
        numChannels: src.numChannels,
      );
      img.fill(dst, color: img.ColorRgb8(255, 255, 255));
      img.compositeImage(dst, src, dstX: pad, dstY: pad);
      return dst;
    } catch (_) {
      return src;
    }
  }

  static img.Image _normalizeSize(img.Image image, {required int maxSize}) {
    if (image.width <= maxSize && image.height <= maxSize) {
      return image;
    }
    return img.copyResize(
      image,
      width: image.width > image.height ? maxSize : null,
      height: image.height >= image.width ? maxSize : null,
      interpolation: img.Interpolation.linear,
    );
  }

  static String? _attemptAllBinarizers(img.Image image) {
    try {
      final converted = image.convert(numChannels: 4);
      final int32List = converted
          .getBytes(order: img.ChannelOrder.abgr)
          .buffer
          .asInt32List();

      final source = RGBLuminanceSource(
        image.width,
        image.height,
        int32List,
      );

      // 1. HybridBinarizer (adaptive 8x8 block thresholding)
      try {
        final bitmap = BinaryBitmap(HybridBinarizer(source));
        final res = QRCodeReader().decode(bitmap);
        if (res.text.isNotEmpty) return res.text;
      } catch (_) {}

      // 2. GlobalHistogramBinarizer (global contrast)
      try {
        final bitmap = BinaryBitmap(GlobalHistogramBinarizer(source));
        final res = QRCodeReader().decode(bitmap);
        if (res.text.isNotEmpty) return res.text;
      } catch (_) {}
    } catch (_) {}

    return null;
  }
}
