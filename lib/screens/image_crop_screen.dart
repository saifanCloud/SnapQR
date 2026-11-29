import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

class CropResult {
  final Uint8List bytes;
  final String? path;
  final bool isCropped;

  CropResult({
    required this.bytes,
    this.path,
    required this.isCropped,
  });
}

enum _DragHandle {
  none,
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
  top,
  bottom,
  left,
  right,
  inside,
}

class ImageCropScreen extends StatefulWidget {
  final Uint8List imageBytes;
  final String? imagePath;

  const ImageCropScreen({
    super.key,
    required this.imageBytes,
    this.imagePath,
  });

  @override
  State<ImageCropScreen> createState() => _ImageCropScreenState();
}

class _ImageCropScreenState extends State<ImageCropScreen> {
  img.Image? _decodedImage;
  Uint8List? _displayBytes;
  bool _isLoading = true;
  bool _isProcessingCrop = false;
  int _rotation = 0; // 0, 90, 180, 270

  // Crop rect in normalized (0.0 to 1.0) coordinates relative to image display bounds
  Rect _cropRectNormalized = const Rect.fromLTWH(0.1, 0.1, 0.8, 0.8);
  _DragHandle _currentHandle = _DragHandle.none;
  Offset? _lastPanPos;

  @override
  void initState() {
    super.initState();
    _loadAndPrepareImage();
  }

  Future<void> _loadAndPrepareImage() async {
    setState(() => _isLoading = true);
    try {
      final img.Image? decoded = img.decodeImage(widget.imageBytes);
      if (decoded != null) {
        // Fix EXIF rotation from mobile cameras
        final baked = img.bakeOrientation(decoded);
        _decodedImage = baked;
        _displayBytes = Uint8List.fromList(img.encodeJpg(baked, quality: 90));
      } else {
        _displayBytes = widget.imageBytes;
      }
    } catch (e) {
      debugPrint('Error decoding image for cropping: $e');
      _displayBytes = widget.imageBytes;
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _rotateImage() {
    if (_decodedImage == null) return;
    setState(() {
      _isLoading = true;
      _rotation = (_rotation + 90) % 360;
    });

    try {
      final rotated = img.copyRotate(_decodedImage!, angle: 90);
      _decodedImage = rotated;
      _displayBytes = Uint8List.fromList(img.encodeJpg(rotated, quality: 90));
      // Reset crop rect to default on rotation
      _cropRectNormalized = const Rect.fromLTWH(0.1, 0.1, 0.8, 0.8);
    } catch (e) {
      debugPrint('Error rotating image: $e');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _resetCrop() {
    setState(() {
      _cropRectNormalized = const Rect.fromLTWH(0.05, 0.05, 0.9, 0.9);
    });
  }

  Future<void> _handleConfirmCrop() async {
    if (_isProcessingCrop) return;
    setState(() => _isProcessingCrop = true);

    try {
      final source = _decodedImage;
      if (source == null) {
        // Fallback: return original
        Navigator.of(context).pop(
          CropResult(
            bytes: widget.imageBytes,
            path: widget.imagePath,
            isCropped: false,
          ),
        );
        return;
      }

      // Calculate pixel crop coordinates
      final int imgW = source.width;
      final int imgH = source.height;

      final int cropX = (_cropRectNormalized.left * imgW).round().clamp(0, imgW - 1);
      final int cropY = (_cropRectNormalized.top * imgH).round().clamp(0, imgH - 1);
      final int cropW = (_cropRectNormalized.width * imgW).round().clamp(10, imgW - cropX);
      final int cropH = (_cropRectNormalized.height * imgH).round().clamp(10, imgH - cropY);

      // Perform crop
      final img.Image cropped = img.copyCrop(
        source,
        x: cropX,
        y: cropY,
        width: cropW,
        height: cropH,
      );

      final Uint8List croppedBytes = Uint8List.fromList(img.encodeJpg(cropped, quality: 95));

      String? croppedFilePath;
      if (!kIsWeb) {
        try {
          final tempDir = await getTemporaryDirectory();
          final tempFile = File(
            '${tempDir.path}/cropped_qr_${DateTime.now().millisecondsSinceEpoch}.jpg',
          );
          await tempFile.writeAsBytes(croppedBytes);
          croppedFilePath = tempFile.path;
        } catch (e) {
          debugPrint('Error saving cropped temp file: $e');
        }
      }

      if (!mounted) return;
      Navigator.of(context).pop(
        CropResult(
          bytes: croppedBytes,
          path: croppedFilePath,
          isCropped: true,
        ),
      );
    } catch (e) {
      debugPrint('Crop processing error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to process cropped image.')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isProcessingCrop = false);
      }
    }
  }

  void _handleScanFull() {
    Navigator.of(context).pop(
      CropResult(
        bytes: _displayBytes ?? widget.imageBytes,
        path: widget.imagePath,
        isCropped: false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0D14),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0A0D14),
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close_rounded, color: Colors.white),
          onPressed: () => Navigator.of(context).pop(null),
        ),
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Crop QR Code',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
            Text(
              'Align to QR code',
              style: TextStyle(
                color: Color(0xFF94A3B8),
                fontSize: 12,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Rotate',
            icon: const Icon(Icons.rotate_right_rounded, color: Colors.white),
            onPressed: _isLoading || _isProcessingCrop ? null : _rotateImage,
          ),
          IconButton(
            tooltip: 'Reset',
            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
            onPressed: _isLoading || _isProcessingCrop ? null : _resetCrop,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _isLoading
                  ? const Center(
                      child: CircularProgressIndicator(color: Color(0xFF00D2B4)),
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        return _buildCropArea(constraints);
                      },
                    ),
            ),
            _buildBottomControls(),
          ],
        ),
      ),
    );
  }

  Widget _buildCropArea(BoxConstraints constraints) {
    if (_decodedImage == null || _displayBytes == null) {
      return const Center(
        child: Text(
          'Unable to load image',
          style: TextStyle(color: Colors.white70),
        ),
      );
    }

    final double availableWidth = constraints.maxWidth;
    final double availableHeight = constraints.maxHeight;

    final double imgAspect = _decodedImage!.width / _decodedImage!.height;
    final double containerAspect = availableWidth / availableHeight;

    double displayWidth;
    double displayHeight;

    if (imgAspect > containerAspect) {
      displayWidth = availableWidth;
      displayHeight = availableWidth / imgAspect;
    } else {
      displayHeight = availableHeight;
      displayWidth = availableHeight * imgAspect;
    }

    final double offsetX = (availableWidth - displayWidth) / 2;
    final double offsetY = (availableHeight - displayHeight) / 2;

    final Rect imageDisplayRect = Rect.fromLTWH(
      offsetX,
      offsetY,
      displayWidth,
      displayHeight,
    );

    // Convert normalized crop rect to pixel coordinates on screen
    final Rect cropPixelRect = Rect.fromLTWH(
      imageDisplayRect.left + _cropRectNormalized.left * imageDisplayRect.width,
      imageDisplayRect.top + _cropRectNormalized.top * imageDisplayRect.height,
      _cropRectNormalized.width * imageDisplayRect.width,
      _cropRectNormalized.height * imageDisplayRect.height,
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (details) {
        final pos = details.localPosition;
        _lastPanPos = pos;
        _currentHandle = _hitTest(pos, cropPixelRect);
      },
      onPanUpdate: (details) {
        if (_currentHandle == _DragHandle.none || _lastPanPos == null) return;
        final delta = details.localPosition - _lastPanPos!;
        _lastPanPos = details.localPosition;

        final double normDeltaX = delta.dx / imageDisplayRect.width;
        final double normDeltaY = delta.dy / imageDisplayRect.height;

        setState(() {
          _cropRectNormalized = _applyDelta(
            _cropRectNormalized,
            _currentHandle,
            normDeltaX,
            normDeltaY,
          );
        });
      },
      onPanEnd: (_) {
        _currentHandle = _DragHandle.none;
        _lastPanPos = null;
      },
      child: Stack(
        children: [
          // Background centered image
          Positioned(
            left: imageDisplayRect.left,
            top: imageDisplayRect.top,
            width: imageDisplayRect.width,
            height: imageDisplayRect.height,
            child: Image.memory(
              _displayBytes!,
              fit: BoxFit.fill,
              gaplessPlayback: true,
            ),
          ),
          // Crop Overlay Painter
          Positioned.fill(
            child: CustomPaint(
              painter: _CropOverlayPainter(
                imageRect: imageDisplayRect,
                cropRect: cropPixelRect,
              ),
            ),
          ),
        ],
      ),
    );
  }

  _DragHandle _hitTest(Offset pos, Rect crop) {
    const double handleRadius = 32.0;

    // Corner hits (highest priority)
    if ((pos - crop.topLeft).distance <= handleRadius) return _DragHandle.topLeft;
    if ((pos - crop.topRight).distance <= handleRadius) return _DragHandle.topRight;
    if ((pos - crop.bottomLeft).distance <= handleRadius) return _DragHandle.bottomLeft;
    if ((pos - crop.bottomRight).distance <= handleRadius) return _DragHandle.bottomRight;

    // Edge hits
    if ((pos.dy - crop.top).abs() <= 20 && pos.dx >= crop.left && pos.dx <= crop.right) {
      return _DragHandle.top;
    }
    if ((pos.dy - crop.bottom).abs() <= 20 && pos.dx >= crop.left && pos.dx <= crop.right) {
      return _DragHandle.bottom;
    }
    if ((pos.dx - crop.left).abs() <= 20 && pos.dy >= crop.top && pos.dy <= crop.bottom) {
      return _DragHandle.left;
    }
    if ((pos.dx - crop.right).abs() <= 20 && pos.dy >= crop.top && pos.dy <= crop.bottom) {
      return _DragHandle.right;
    }

    // Inside hit (drag whole box)
    if (crop.contains(pos)) {
      return _DragHandle.inside;
    }

    return _DragHandle.none;
  }

  Rect _applyDelta(Rect rect, _DragHandle handle, double dx, double dy) {
    const double minSize = 0.08; // Min 8% of image dimension

    double left = rect.left;
    double top = rect.top;
    double right = rect.right;
    double bottom = rect.bottom;

    switch (handle) {
      case _DragHandle.topLeft:
        left = (left + dx).clamp(0.0, right - minSize);
        top = (top + dy).clamp(0.0, bottom - minSize);
        break;
      case _DragHandle.topRight:
        right = (right + dx).clamp(left + minSize, 1.0);
        top = (top + dy).clamp(0.0, bottom - minSize);
        break;
      case _DragHandle.bottomLeft:
        left = (left + dx).clamp(0.0, right - minSize);
        bottom = (bottom + dy).clamp(top + minSize, 1.0);
        break;
      case _DragHandle.bottomRight:
        right = (right + dx).clamp(left + minSize, 1.0);
        bottom = (bottom + dy).clamp(top + minSize, 1.0);
        break;
      case _DragHandle.top:
        top = (top + dy).clamp(0.0, bottom - minSize);
        break;
      case _DragHandle.bottom:
        bottom = (bottom + dy).clamp(top + minSize, 1.0);
        break;
      case _DragHandle.left:
        left = (left + dx).clamp(0.0, right - minSize);
        break;
      case _DragHandle.right:
        right = (right + dx).clamp(left + minSize, 1.0);
        break;
      case _DragHandle.inside:
        final double width = rect.width;
        final double height = rect.height;
        left = (left + dx).clamp(0.0, 1.0 - width);
        top = (top + dy).clamp(0.0, 1.0 - height);
        right = left + width;
        bottom = top + height;
        break;
      case _DragHandle.none:
        break;
    }

    return Rect.fromLTRB(left, top, right, bottom);
  }

  Widget _buildBottomControls() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      decoration: BoxDecoration(
        color: const Color(0xFF161B22),
        border: Border(
          top: BorderSide(
            color: Colors.white.withValues(alpha: 0.08),
            width: 1,
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(
                Icons.lightbulb_outline_rounded,
                size: 16,
                color: Color(0xFF00D2B4),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Drag corners to fit QR code.',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.7),
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _isProcessingCrop ? null : _handleScanFull,
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.2),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Scan Full',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: ElevatedButton.icon(
                  onPressed: _isProcessingCrop ? null : _handleConfirmCrop,
                  icon: _isProcessingCrop
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Color(0xFF0A0D14),
                          ),
                        )
                      : const Icon(Icons.crop_free_rounded, size: 20),
                  label: Text(
                    _isProcessingCrop ? 'Processing...' : 'Crop & Scan',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00D2B4),
                    foregroundColor: const Color(0xFF0A0D14),
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  final Rect imageRect;
  final Rect cropRect;

  _CropOverlayPainter({
    required this.imageRect,
    required this.cropRect,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // 1. Dim the area outside the crop rectangle
    final backgroundPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.65)
      ..style = PaintingStyle.fill;

    final outerPath = Path()..addRect(imageRect);
    final innerPath = Path()..addRect(cropRect);
    final dimmedPath = Path.combine(PathOperation.difference, outerPath, innerPath);
    canvas.drawPath(dimmedPath, backgroundPaint);

    // 2. Draw border around the crop rectangle
    final borderPaint = Paint()
      ..color = const Color(0xFF00D2B4)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRect(cropRect, borderPaint);

    // 3. Draw 3x3 Grid inside crop rectangle
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.25)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;

    final double thirdW = cropRect.width / 3;
    final double thirdH = cropRect.height / 3;

    canvas.drawLine(
      Offset(cropRect.left + thirdW, cropRect.top),
      Offset(cropRect.left + thirdW, cropRect.bottom),
      gridPaint,
    );
    canvas.drawLine(
      Offset(cropRect.left + 2 * thirdW, cropRect.top),
      Offset(cropRect.left + 2 * thirdW, cropRect.bottom),
      gridPaint,
    );
    canvas.drawLine(
      Offset(cropRect.left, cropRect.top + thirdH),
      Offset(cropRect.right, cropRect.top + thirdH),
      gridPaint,
    );
    canvas.drawLine(
      Offset(cropRect.left, cropRect.top + 2 * thirdH),
      Offset(cropRect.right, cropRect.top + 2 * thirdH),
      gridPaint,
    );

    // 4. Draw bold corner handles (L-shapes)
    final cornerPaint = Paint()
      ..color = const Color(0xFF00D2B4)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round;

    final double cornerLen = (cropRect.width * 0.12).clamp(16.0, 28.0);

    // Top-Left
    canvas.drawLine(cropRect.topLeft, cropRect.topLeft + Offset(cornerLen, 0), cornerPaint);
    canvas.drawLine(cropRect.topLeft, cropRect.topLeft + Offset(0, cornerLen), cornerPaint);

    // Top-Right
    canvas.drawLine(cropRect.topRight, cropRect.topRight + Offset(-cornerLen, 0), cornerPaint);
    canvas.drawLine(cropRect.topRight, cropRect.topRight + Offset(0, cornerLen), cornerPaint);

    // Bottom-Left
    canvas.drawLine(cropRect.bottomLeft, cropRect.bottomLeft + Offset(cornerLen, 0), cornerPaint);
    canvas.drawLine(cropRect.bottomLeft, cropRect.bottomLeft + Offset(0, -cornerLen), cornerPaint);

    // Bottom-Right
    canvas.drawLine(cropRect.bottomRight, cropRect.bottomRight + Offset(-cornerLen, 0), cornerPaint);
    canvas.drawLine(cropRect.bottomRight, cropRect.bottomRight + Offset(0, -cornerLen), cornerPaint);
  }

  @override
  bool shouldRepaint(covariant _CropOverlayPainter oldDelegate) {
    return oldDelegate.imageRect != imageRect || oldDelegate.cropRect != cropRect;
  }
}
