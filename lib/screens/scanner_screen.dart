import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import '../models/scan_result.dart';
import '../services/gallery_permission_service.dart';
import '../services/qr_image_decoder.dart';
import '../widgets/link_preview_sheet.dart';
import 'image_crop_screen.dart';

class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key});

  /// Checks whether the detected [barcode] is properly positioned in the center
  /// of [scanWindowRect] when mapped from camera [captureSize] to [viewportSize].
  static bool isBarcodeCenteredInBox({
    required Barcode barcode,
    required Size captureSize,
    required Size viewportSize,
    required Rect scanWindowRect,
  }) {
    final corners = barcode.corners;
    if (corners.isEmpty ||
        captureSize.width <= 0 ||
        captureSize.height <= 0 ||
        viewportSize.width <= 0 ||
        viewportSize.height <= 0) {
      return true;
    }

    double imgWidth = captureSize.width;
    double imgHeight = captureSize.height;
    final bool screenIsPortrait = viewportSize.height > viewportSize.width;
    final bool imageIsLandscape = imgWidth > imgHeight;
    if (screenIsPortrait && imageIsLandscape) {
      final bool cornersExceedHeight =
          corners.any((c) => c.dy > imgHeight && c.dy <= imgWidth);
      if (cornersExceedHeight) {
        imgWidth = captureSize.height;
        imgHeight = captureSize.width;
      }
    }

    // Map camera buffer coordinates to MobileScanner widget coordinates (BoxFit.cover)
    final double scaleX = viewportSize.width / imgWidth;
    final double scaleY = viewportSize.height / imgHeight;
    final double scale = math.max(scaleX, scaleY);
    final double offsetX = (viewportSize.width - imgWidth * scale) / 2.0;
    final double offsetY = (viewportSize.height - imgHeight * scale) / 2.0;

    final List<Offset> mappedCorners = corners
        .map((c) => Offset(c.dx * scale + offsetX, c.dy * scale + offsetY))
        .toList();

    double sumX = 0;
    double sumY = 0;
    for (final pt in mappedCorners) {
      sumX += pt.dx;
      sumY += pt.dy;
    }

    final Offset qrCenter = Offset(
      sumX / mappedCorners.length,
      sumY / mappedCorners.length,
    );

    // Every corner of the QR code must be inside the scan box (with a small 8px margin)
    final Rect allowedOuterRect = scanWindowRect.inflate(8.0);
    for (final pt in mappedCorners) {
      if (!allowedOuterRect.contains(pt)) {
        return false;
      }
    }

    // The center of the QR code must be inside the central area of the scan box
    final Rect centerTargetRect =
        scanWindowRect.deflate(scanWindowRect.width * 0.175);
    if (!centerTargetRect.contains(qrCenter)) {
      return false;
    }

    return true;
  }

  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const Duration _requiredHoldDuration = Duration(seconds: 2);
  static const Duration _lostDetectionTimeout = Duration(milliseconds: 550);
  static const Duration _warningDisplayDuration = Duration(milliseconds: 1600);

  late final MobileScannerController _controller;
  final ImagePicker _picker = ImagePicker();
  late AnimationController _animationController;
  late Animation<double> _scanLineAnimation;
  bool _isScanCompleted = false;
  bool _isProcessingGallery = false;
  bool _isAnalyzing = false;

  PermissionStatus? _cameraPermissionStatus;
  bool _isCheckingPermission = true;

  // 2-second center-hold detection state
  String? _holdingQrValue;
  DateTime? _holdStartTime;
  double _holdProgress = 0.0;
  bool _showOffCenterWarning = false;
  Timer? _holdTickTimer;
  Timer? _lostQrTimer;
  Timer? _warningHideTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _controller = MobileScannerController(
      formats: const [BarcodeFormat.qrCode],
      // Use unrestricted so the exact same QR code is continuously reported
      // on every camera frame without duplicate suppression.
      detectionSpeed: DetectionSpeed.unrestricted,
      autoStart: false,
    );

    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat(reverse: true);

    _scanLineAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _animationController, curve: Curves.easeInOut),
    );

    _checkAndRequestPermission();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      if (_isProcessingGallery) return;
      Permission.camera.status.then((status) async {
        if (!mounted || _isProcessingGallery) return;
        setState(() => _cameraPermissionStatus = status);
        if (status.isGranted && !_isScanCompleted) {
          _resetHoldState();
          try {
            await _controller.start();
          } catch (_) {}
        }
      });
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _resetHoldState();
      try {
        _controller.stop();
      } catch (_) {}
    }
  }

  void _resetHoldState({bool keepWarning = false}) {
    _holdTickTimer?.cancel();
    _holdTickTimer = null;
    _lostQrTimer?.cancel();
    _lostQrTimer = null;
    if (!keepWarning) {
      _warningHideTimer?.cancel();
      _warningHideTimer = null;
    }

    final bool needsRebuild = _holdingQrValue != null ||
        _holdProgress != 0.0 ||
        (!keepWarning && _showOffCenterWarning);

    _holdingQrValue = null;
    _holdStartTime = null;
    _holdProgress = 0.0;
    if (!keepWarning) {
      _showOffCenterWarning = false;
    }

    if (needsRebuild && mounted) {
      setState(() {});
    }
  }

  void _triggerOffCenterWarning() {
    _holdTickTimer?.cancel();
    _holdTickTimer = null;
    _lostQrTimer?.cancel();
    _lostQrTimer = null;
    _warningHideTimer?.cancel();

    _holdingQrValue = null;
    _holdStartTime = null;
    _holdProgress = 0.0;

    if (mounted) {
      setState(() {
        _showOffCenterWarning = true;
      });
    }

    _warningHideTimer = Timer(_warningDisplayDuration, () {
      if (!mounted) return;
      setState(() {
        _showOffCenterWarning = false;
      });
    });
  }

  void _onCameraDetect({
    required BarcodeCapture capture,
    required Size viewportSize,
    required Rect scanWindowRect,
  }) {
    if (_isScanCompleted || _isProcessingGallery || _isAnalyzing) return;

    final List<Barcode> validBarcodes = [];
    for (final barcode in capture.barcodes) {
      final value = barcode.displayValue ?? barcode.rawValue;
      if (value != null && value.trim().isNotEmpty) {
        validBarcodes.add(barcode);
      }
    }

    if (validBarcodes.isEmpty) return;

    Barcode? centeredBarcode;
    for (final barcode in validBarcodes) {
      if (ScannerScreen.isBarcodeCenteredInBox(
        barcode: barcode,
        captureSize: capture.size,
        viewportSize: viewportSize,
        scanWindowRect: scanWindowRect,
      )) {
        centeredBarcode = barcode;
        break;
      }
    }

    // QR code is detected, but it is outside the center box
    if (centeredBarcode == null) {
      _triggerOffCenterWarning();
      return;
    }

    final String detectedValue =
        (centeredBarcode.displayValue ?? centeredBarcode.rawValue)!.trim();

    // Refresh watchdog timer: if the QR leaves the center box or disappears
    // before 2 seconds complete, cancel the hold and warn the user.
    _lostQrTimer?.cancel();
    _lostQrTimer = Timer(_lostDetectionTimeout, () {
      if (!mounted || _isScanCompleted) return;
      if (_holdingQrValue != null) {
        _triggerOffCenterWarning();
      }
    });

    // Clear off-center warning since QR is now properly centered
    _warningHideTimer?.cancel();
    _warningHideTimer = null;

    // Start 2-second hold if not already holding this QR value
    if (_holdingQrValue != detectedValue || _holdStartTime == null) {
      _holdTickTimer?.cancel();
      _holdingQrValue = detectedValue;
      _holdStartTime = DateTime.now();
      _holdProgress = 0.0;

      if (mounted) {
        setState(() {
          _showOffCenterWarning = false;
        });
      }

      _holdTickTimer = Timer.periodic(const Duration(milliseconds: 50), (timer) {
        if (!mounted || _isScanCompleted || _holdStartTime == null || _holdingQrValue == null) {
          timer.cancel();
          return;
        }

        final int elapsedMs =
            DateTime.now().difference(_holdStartTime!).inMilliseconds;
        final double nextProgress =
            (elapsedMs / _requiredHoldDuration.inMilliseconds).clamp(0.0, 1.0);

        if (elapsedMs >= _requiredHoldDuration.inMilliseconds) {
          final String completedValue = _holdingQrValue!;
          _resetHoldState();
          _handleQrCodeDetected(completedValue);
        } else {
          setState(() {
            _holdProgress = nextProgress;
            _showOffCenterWarning = false;
          });
        }
      });
    } else if (_showOffCenterWarning && mounted) {
      setState(() {
        _showOffCenterWarning = false;
      });
    }
  }

  Future<void> _checkAndRequestPermission() async {
    setState(() => _isCheckingPermission = true);
    var status = await Permission.camera.status;
    if (!status.isGranted && !status.isPermanentlyDenied) {
      status = await Permission.camera.request();
    }
    if (!mounted) return;
    setState(() {
      _cameraPermissionStatus = status;
      _isCheckingPermission = false;
    });
    if (status.isGranted) {
      try {
        await _controller.start();
      } catch (_) {}
    }
  }

  Future<void> _handleQrCodeDetected(String rawValue) async {
    if (_isScanCompleted) return;
    _resetHoldState();

    // Security: reject oversized payloads
    if (rawValue.length > 4096) {
      _showSnackBar('QR code payload is too long.', isError: true);
      return;
    }

    setState(() => _isScanCompleted = true);
    try {
      await _controller.stop();
    } catch (_) {}
    if (!mounted) return;

    final action = await LinkPreviewSheet.show(context, rawContent: rawValue);
    if (!mounted) return;

    if (action == LinkPreviewAction.open) {
      Navigator.of(context).pop(ScanResult(url: rawValue, shouldLaunch: true));
    } else if (action == LinkPreviewAction.copy) {
      _showSnackBar('Link copied to clipboard!');
      Navigator.of(context).pop(ScanResult(url: rawValue, shouldLaunch: false));
    } else {
      // Reset hold state so even the exact same QR code requires a fresh 2-second center hold
      _resetHoldState();
      if (mounted) setState(() => _isScanCompleted = false);
      try {
        await _controller.start();
      } catch (_) {}
    }
  }

  Future<void> _scanFromGallery() async {
    if (_isProcessingGallery || _isAnalyzing) return;

    _resetHoldState();
    setState(() => _isProcessingGallery = true);

    // Stop live camera to avoid resource conflict
    try {
      await _controller.stop();
    } catch (_) {}

    if (!mounted) return;

    try {
      // 1. Ensure gallery permission is requested first
      final bool hasPermission = await GalleryPermissionService.requestGalleryPermission(context);
      if (!hasPermission) {
        _isProcessingGallery = false;
        if (mounted && !_isScanCompleted && _cameraPermissionStatus == PermissionStatus.granted) {
          try {
            await _controller.start();
          } catch (_) {}
        }
        return;
      }

      XFile? image;
      try {
        image = await _picker.pickImage(
          source: ImageSource.gallery,
          maxWidth: 1920,
          maxHeight: 1920,
          imageQuality: 90,
        );
      } on PlatformException {
        _isProcessingGallery = false;
        if (mounted) {
          await GalleryPermissionService.showPermanentlyDeniedDialog(context);
        }
        return;
      }

      if (image == null) {
        // User cancelled image selection
        _isProcessingGallery = false;
        if (mounted && !_isScanCompleted && _cameraPermissionStatus == PermissionStatus.granted) {
          try {
            await _controller.start();
          } catch (_) {}
        }
        return;
      }
      final XFile pickedFile = image;

      final bytes = await pickedFile.readAsBytes();
      if (!mounted) return;

      // 2. Open crop screen to frame off-center or screen-captured QR codes
      final CropResult? cropResult = await Navigator.of(context).push<CropResult>(
        MaterialPageRoute(
          builder: (context) => ImageCropScreen(
            imageBytes: bytes,
            imagePath: pickedFile.path,
          ),
        ),
      );

      if (cropResult == null) {
        // User cancelled crop screen
        _isProcessingGallery = false;
        if (mounted && !_isScanCompleted && _cameraPermissionStatus == PermissionStatus.granted) {
          try {
            await _controller.start();
          } catch (_) {}
        }
        return;
      }

      if (mounted) {
        setState(() => _isAnalyzing = true);
      }

      String? detectedValue;

      // Native Platform (Android/iOS): Try ML Kit first if file path is available
      if (!kIsWeb && cropResult.path != null) {
        try {
          final BarcodeCapture? barcode = await _controller.analyzeImage(cropResult.path!);
          if (barcode != null && barcode.barcodes.isNotEmpty) {
            for (final b in barcode.barcodes) {
              final val = b.displayValue ?? b.rawValue;
              if (val != null && val.trim().isNotEmpty) {
                detectedValue = val.trim();
                break;
              }
            }
          }
        } catch (e) {
          debugPrint('Mobile ML Kit analyzeImage error: $e');
        }
      }

      // Fallback: Pure Dart ZXing decoder dengan enhancement kontras/resolusi
      if (detectedValue == null || detectedValue.isEmpty) {
        try {
          detectedValue = QrImageDecoder.decodeBytes(cropResult.bytes);
        } catch (e) {
          debugPrint('Fallback decode error: $e');
        }
      }

      if (mounted) {
        setState(() => _isAnalyzing = false);
      }

      if (detectedValue != null && detectedValue.trim().isNotEmpty) {
        _isProcessingGallery = false;
        await _handleQrCodeDetected(detectedValue.trim());
        return;
      }

      _showSnackBar(
        cropResult.isCropped
            ? 'No QR code found. Try cropping closer to the QR code.'
            : 'No QR code found in this image.',
      );
    } catch (e) {
      debugPrint('Error scanning gallery image: $e');
      if (mounted) {
        setState(() => _isAnalyzing = false);
      }
      _showSnackBar('Failed to read image.', isError: true);
    } finally {
      _isProcessingGallery = false;
      if (mounted && !_isScanCompleted && _cameraPermissionStatus == PermissionStatus.granted) {
        _resetHoldState();
        try {
          await _controller.start();
        } catch (_) {}
      }
    }
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              isError ? Icons.warning_rounded : Icons.check_circle_rounded,
              size: 15,
              color: isError
                  ? const Color(0xFFEF4444)
                  : Colors.white.withValues(alpha: 0.6),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF242424),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _holdTickTimer?.cancel();
    _lostQrTimer?.cancel();
    _warningHideTimer?.cancel();
    _animationController.dispose();
    _controller.dispose();
    super.dispose();
  }

  Widget _buildPermissionDeniedUI({required bool isPermanentlyDenied}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.04),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.08),
                  width: 1,
                ),
              ),
              child: Icon(
                Icons.videocam_off_rounded,
                size: 36,
                color: Colors.white.withValues(alpha: 0.35),
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              'Camera Access Required',
              style: TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              isPermanentlyDenied
                  ? 'Camera permission permanently denied. Open settings to enable it.'
                  : 'This app requires camera access to scan QR codes.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.40),
                fontSize: 13,
                height: 1.6,
              ),
            ),
            const SizedBox(height: 28),
            GestureDetector(
              onTap: isPermanentlyDenied
                  ? () => openAppSettings()
                  : _checkAndRequestPermission,
              child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 28, vertical: 13),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.12),
                  ),
                ),
                child: Text(
                  isPermanentlyDenied ? 'Open Settings' : 'Grant Camera Access',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isPermissionGranted =
        _cameraPermissionStatus == PermissionStatus.granted;
    final isPermanentlyDenied =
        _cameraPermissionStatus == PermissionStatus.permanentlyDenied;
    final bool isHoldingCenter =
        _holdingQrValue != null && !_isScanCompleted;
    final double remainingSeconds =
        ((1.0 - _holdProgress) * (_requiredHoldDuration.inMilliseconds / 1000.0))
            .clamp(0.0, 2.0);

    final Color activeFrameColor = isHoldingCenter
        ? const Color(0xFF10B981)
        : (_showOffCenterWarning
            ? const Color(0xFFF59E0B)
            : Colors.white.withValues(alpha: 0.75));

    final Color activeBorderColor = isHoldingCenter
        ? const Color(0xFF10B981).withValues(alpha: 0.45)
        : (_showOffCenterWarning
            ? const Color(0xFFF59E0B).withValues(alpha: 0.45)
            : Colors.white.withValues(alpha: 0.15));

    return Scaffold(
      backgroundColor: Colors.black,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: GestureDetector(
          onTap: () => Navigator.of(context).pop(),
          child: Container(
            margin: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.08),
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.10),
                width: 1,
              ),
            ),
            child: const Icon(
              Icons.arrow_back_ios_new_rounded,
              color: Colors.white,
              size: 16,
            ),
          ),
        ),
        title: const Text(
          'SCAN QR',
          style: TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w600,
            letterSpacing: 3.0,
          ),
        ),
        centerTitle: true,
        actions: [
          if (isPermissionGranted) ...[
            // Zoom
            ValueListenableBuilder<MobileScannerState>(
              valueListenable: _controller,
              builder: (context, state, child) {
                final isZoomed = state.zoomScale > 0.0;
                return _buildAppBarAction(
                  icon: isZoomed
                      ? Icons.zoom_out_rounded
                      : Icons.zoom_in_rounded,
                  isActive: isZoomed,
                  onTap: () =>
                      _controller.setZoomScale(isZoomed ? 0.0 : 0.5),
                );
              },
            ),
            // Torch
            ValueListenableBuilder<MobileScannerState>(
              valueListenable: _controller,
              builder: (context, state, child) {
                final isTorchOn = state.torchState == TorchState.on;
                return _buildAppBarAction(
                  icon: isTorchOn
                      ? Icons.flash_on_rounded
                      : Icons.flash_off_rounded,
                  isActive: isTorchOn,
                  onTap: () => _controller.toggleTorch(),
                );
              },
            ),
          ],
          // Gallery (always accessible)
          _buildAppBarAction(
            icon: Icons.photo_library_outlined,
            isActive: _isProcessingGallery,
            onTap: _scanFromGallery,
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final viewportSize =
              Size(constraints.maxWidth, constraints.maxHeight);
          final scanWindowSize = viewportSize.width * 0.65;
          final scanWindowTop =
              (viewportSize.height - scanWindowSize) / 2 - 40;
          final scanWindowRect = Rect.fromCenter(
            center: Offset(
              viewportSize.width / 2,
              scanWindowTop + (scanWindowSize / 2),
            ),
            width: scanWindowSize,
            height: scanWindowSize,
          );

          return Stack(
            children: [
              // Camera or permission state
              if (_isCheckingPermission)
                const Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.5,
                      valueColor:
                          AlwaysStoppedAnimation<Color>(Colors.white54),
                    ),
                  ),
                )
              else if (!isPermissionGranted)
                _buildPermissionDeniedUI(
                    isPermanentlyDenied: isPermanentlyDenied)
              else
                MobileScanner(
                  controller: _controller,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error) {
                    final msg = error.errorCode ==
                            MobileScannerErrorCode.permissionDenied
                        ? 'Camera permission denied.'
                        : 'Camera is unavailable.';
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.videocam_off_rounded,
                                size: 36,
                                color: Colors.white.withValues(alpha: 0.3)),
                            const SizedBox(height: 14),
                            Text(
                              msg,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.5),
                                  fontSize: 13),
                            ),
                            const SizedBox(height: 20),
                            GestureDetector(
                              onTap: () => _controller.start(),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 20, vertical: 10),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.07),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color: Colors.white
                                          .withValues(alpha: 0.12)),
                                ),
                                child: const Text(
                                  'Try Again',
                                  style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                  onDetect: (BarcodeCapture capture) {
                    _onCameraDetect(
                      capture: capture,
                      viewportSize: viewportSize,
                      scanWindowRect: scanWindowRect,
                    );
                  },
                ),

              // Overlay mask (dark surround)
              if (isPermissionGranted)
                Positioned.fill(
                  child: CustomPaint(
                    painter: _ScannerOverlayPainter(
                      scanWindow: scanWindowRect,
                      borderRadius: 20,
                      overlayColor: Colors.black.withValues(alpha: 0.72),
                    ),
                  ),
                ),

              // Frame + laser
              if (isPermissionGranted)
                Positioned(
                  left: scanWindowRect.left,
                  top: scanWindowRect.top,
                  width: scanWindowSize,
                  height: scanWindowSize,
                  child: Stack(
                    children: [
                      // Subtle border
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: activeBorderColor,
                            width: isHoldingCenter || _showOffCenterWarning
                                ? 1.5
                                : 1.0,
                          ),
                          borderRadius: BorderRadius.circular(20),
                        ),
                      ),

                      // Laser line
                      AnimatedBuilder(
                        animation: _scanLineAnimation,
                        builder: (context, child) {
                          final top = _scanLineAnimation.value *
                                  (scanWindowSize - 48) +
                              24;
                          final laserColor = isHoldingCenter
                              ? const Color(0xFF10B981)
                              : (_showOffCenterWarning
                                  ? const Color(0xFFF59E0B)
                                  : Colors.white);
                          return Positioned(
                            top: top,
                            left: 18,
                            right: 18,
                            child: Container(
                              height: 1.5,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    Colors.transparent,
                                    laserColor.withValues(alpha: 0.6),
                                    laserColor.withValues(alpha: 0.9),
                                    laserColor.withValues(alpha: 0.6),
                                    Colors.transparent,
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),

                      // Corner brackets
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _ScannerFramePainter(
                            color: activeFrameColor,
                            strokeWidth: 3.0,
                            borderRadius: 20,
                            cornerLength: 28,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // Status / Warning / Countdown feedback below scan box
              if (isPermissionGranted)
                Positioned(
                  top: scanWindowRect.bottom + 20,
                  left: 24,
                  right: 24,
                  child: Center(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: _showOffCenterWarning
                          ? Container(
                              key: const ValueKey('warning_off_center'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF59E0B)
                                    .withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: const Color(0xFFF59E0B)
                                      .withValues(alpha: 0.65),
                                  width: 1.2,
                                ),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.center_focus_weak_rounded,
                                    color: Color(0xFFFBBF24),
                                    size: 18,
                                  ),
                                  SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      'Center QR code in box',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: Color(0xFFFDE68A),
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        letterSpacing: 0.2,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : isHoldingCenter
                              ? Container(
                                  key: const ValueKey('holding_center'),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF10B981)
                                        .withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: const Color(0xFF10B981)
                                          .withValues(alpha: 0.55),
                                      width: 1.2,
                                    ),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              valueColor:
                                                  AlwaysStoppedAnimation<Color>(
                                                Color(0xFF34D399),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Text(
                                            'Hold steady...',
                                            style: const TextStyle(
                                              color: Color(0xFFA7F3D0),
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              letterSpacing: 0.2,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      SizedBox(
                                        width: 180,
                                        child: ClipRRect(
                                          borderRadius:
                                              BorderRadius.circular(4),
                                          child: LinearProgressIndicator(
                                            value: _holdProgress,
                                            minHeight: 4,
                                            backgroundColor: Colors.white
                                                .withValues(alpha: 0.15),
                                            valueColor:
                                                const AlwaysStoppedAnimation<
                                                    Color>(
                                              Color(0xFF10B981),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : Text(
                                  key: const ValueKey('idle_instruction'),
                                  'Center QR code in box',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.45),
                                    fontSize: 12,
                                    letterSpacing: 0.3,
                                  ),
                                ),
                    ),
                  ),
                ),

              // Loading overlay while analyzing gallery image
              if (_isAnalyzing)
                Positioned.fill(
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.70),
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 24, vertical: 20),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E1E1E),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.08),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 26,
                              height: 26,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  Colors.white.withValues(alpha: 0.85),
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              'Analyzing image...',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.80),
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildAppBarAction({
    required IconData icon,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(right: 6, top: 10, bottom: 10),
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: isActive
              ? Colors.white.withValues(alpha: 0.15)
              : Colors.white.withValues(alpha: 0.07),
          shape: BoxShape.circle,
          border: Border.all(
            color: Colors.white.withValues(alpha: isActive ? 0.20 : 0.09),
            width: 1,
          ),
        ),
        child: Icon(
          icon,
          size: 17,
          color: isActive ? Colors.white : Colors.white.withValues(alpha: 0.55),
        ),
      ),
    );
  }
}

// ─── Overlay Painter ───────────────────────────────────────────────────────────

class _ScannerOverlayPainter extends CustomPainter {
  final Rect scanWindow;
  final double borderRadius;
  final Color overlayColor;

  const _ScannerOverlayPainter({
    required this.scanWindow,
    required this.borderRadius,
    required this.overlayColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final backgroundPath = Path()
      ..addRect(Rect.fromLTWH(0, 0, size.width, size.height));

    final cutoutPath = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          scanWindow,
          Radius.circular(borderRadius),
        ),
      );

    final combined = Path.combine(
      PathOperation.difference,
      backgroundPath,
      cutoutPath,
    );

    canvas.drawPath(combined, Paint()..color = overlayColor);
  }

  @override
  bool shouldRepaint(covariant _ScannerOverlayPainter old) =>
      old.scanWindow != scanWindow ||
      old.borderRadius != borderRadius ||
      old.overlayColor != overlayColor;
}

// ─── Frame Painter ─────────────────────────────────────────────────────────────

class _ScannerFramePainter extends CustomPainter {
  final Color color;
  final double strokeWidth;
  final double borderRadius;
  final double cornerLength;

  _ScannerFramePainter({
    required this.color,
    required this.strokeWidth,
    required this.borderRadius,
    required this.cornerLength,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final path = Path();

    // Top-left
    path.moveTo(0, cornerLength);
    path.lineTo(0, borderRadius);
    path.arcToPoint(Offset(borderRadius, 0),
        radius: Radius.circular(borderRadius), clockwise: true);
    path.lineTo(cornerLength, 0);

    // Top-right
    path.moveTo(size.width - cornerLength, 0);
    path.lineTo(size.width - borderRadius, 0);
    path.arcToPoint(Offset(size.width, borderRadius),
        radius: Radius.circular(borderRadius), clockwise: true);
    path.lineTo(size.width, cornerLength);

    // Bottom-right
    path.moveTo(size.width, size.height - cornerLength);
    path.lineTo(size.width, size.height - borderRadius);
    path.arcToPoint(Offset(size.width - borderRadius, size.height),
        radius: Radius.circular(borderRadius), clockwise: true);
    path.lineTo(size.width - cornerLength, size.height);

    // Bottom-left
    path.moveTo(cornerLength, size.height);
    path.lineTo(borderRadius, size.height);
    path.arcToPoint(Offset(0, size.height - borderRadius),
        radius: Radius.circular(borderRadius), clockwise: true);
    path.lineTo(0, size.height - cornerLength);

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _ScannerFramePainter old) =>
      old.color != color ||
      old.strokeWidth != strokeWidth ||
      old.borderRadius != borderRadius ||
      old.cornerLength != cornerLength;
}
