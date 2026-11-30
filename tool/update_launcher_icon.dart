import 'dart:io';
import 'package:image/image.dart' as img;

void main() {
  final logoFile = File('assets/logo.png');
  if (!logoFile.existsSync()) {
    print('Error: assets/logo.png not found!');
    exit(1);
  }

  print('Reading assets/logo.png...');
  final bytes = logoFile.readAsBytesSync();
  final image = img.decodeImage(bytes);
  if (image == null) {
    print('Error: Failed to decode assets/logo.png!');
    exit(1);
  }

  print('Image dimensions: ${image.width}x${image.height}');

  // Crop the central square containing the circular logo emblem
  final cropSize = image.height; // 558
  final cropX = (image.width - cropSize) ~/ 2; // (1024 - 558) / 2 = 233
  final croppedEmblem = img.copyCrop(
    image,
    x: cropX,
    y: 0,
    width: cropSize,
    height: cropSize,
  );

  // Create a square master icon (512x512) with nice safe-zone margin
  // for Android circular / adaptive icon masks.
  final master = img.Image(width: 512, height: 512);
  // Fill with pure white or transparent matching the emblem background
  img.fill(master, color: img.ColorRgba8(255, 255, 255, 255));

  // Resize emblem to 460x460 (giving ~26px margin around)
  final resizedEmblem = img.copyResize(
    croppedEmblem,
    width: 470,
    height: 470,
    interpolation: img.Interpolation.cubic,
  );

  // Composite emblem onto the center of master
  final offsetX = (master.width - resizedEmblem.width) ~/ 2;
  final offsetY = (master.height - resizedEmblem.height) ~/ 2;
  img.compositeImage(
    master,
    resizedEmblem,
    dstX: offsetX,
    dstY: offsetY,
  );

  final mipmaps = {
    'android/app/src/main/res/mipmap-mdpi/ic_launcher.png': 48,
    'android/app/src/main/res/mipmap-hdpi/ic_launcher.png': 72,
    'android/app/src/main/res/mipmap-xhdpi/ic_launcher.png': 96,
    'android/app/src/main/res/mipmap-xxhdpi/ic_launcher.png': 144,
    'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png': 192,
  };

  for (final entry in mipmaps.entries) {
    final path = entry.key;
    final size = entry.value;

    final resized = img.copyResize(
      master,
      width: size,
      height: size,
      interpolation: img.Interpolation.cubic,
    );

    final pngBytes = img.encodePng(resized);
    final outFile = File(path);
    outFile.parent.createSync(recursive: true);
    outFile.writeAsBytesSync(pngBytes);
    print('Generated: $path (${size}x$size)');
  }

  print('All Android launcher icons successfully updated with assets/logo.png!');
}
