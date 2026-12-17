import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:zxing2/qrcode.dart';

/// Decode a QR code from raw RGBA pixels (checks both normal and mirrored orientations
/// so front-facing Windows tablet webcams and rear cameras both scan effortlessly).
String? _decodeQrInIsolate(Map<String, dynamic> payload) {
  final Uint8List rgbaBytes = payload['bytes'] as Uint8List;
  final int width = payload['width'] as int;
  final int height = payload['height'] as int;

  if (width <= 0 || height <= 0 || rgbaBytes.length < width * height * 4) {
    return null;
  }

  final Int32List pixels = rgbaBytes.buffer.asInt32List(
    rgbaBytes.offsetInBytes,
    width * height,
  );
  final reader = QRCodeReader();

  // 1. Try normal orientation with HybridBinarizer
  try {
    final source = RGBLuminanceSource(width, height, pixels);
    final bitmap = BinaryBitmap(HybridBinarizer(source));
    final result = reader.decode(bitmap);
    if (result.text.trim().isNotEmpty) {
      return result.text.trim();
    }
  } catch (_) {}

  // 2. Try horizontally mirrored orientation (common on Windows front cameras)
  try {
    final Int32List mirrored = Int32List(width * height);
    for (int y = 0; y < height; y++) {
      final int rowStart = y * width;
      for (int x = 0; x < width; x++) {
        mirrored[rowStart + x] = pixels[rowStart + (width - 1 - x)];
      }
    }
    final source = RGBLuminanceSource(width, height, mirrored);
    final bitmap = BinaryBitmap(HybridBinarizer(source));
    final result = reader.decode(bitmap);
    if (result.text.trim().isNotEmpty) {
      return result.text.trim();
    }
  } catch (_) {}

  // 3. Fallback: Try GlobalHistogramBinarizer for low-contrast/washed-out phone screens
  try {
    final source = RGBLuminanceSource(width, height, pixels);
    final bitmap = BinaryBitmap(GlobalHistogramBinarizer(source));
    final result = reader.decode(bitmap);
    if (result.text.trim().isNotEmpty) {
      return result.text.trim();
    }
  } catch (_) {}

  return null;
}

class WindowsCameraManager extends ChangeNotifier {
  final GlobalKey previewRepaintKey = GlobalKey();
  final void Function(String qrValue, Uint8List? framePngBytes)? onQrDetected;

  List<CameraDescription> _cameras = [];
  int _selectedCameraIndex = 0;
  CameraController? _controller;
  bool _isInitializing = false;
  bool _isDisposed = false;
  bool _isScanningFrame = false;
  bool _torchEnabled = false;
  String? _errorMessage;
  Timer? _scanTimer;

  WindowsCameraManager({this.onQrDetected});

  CameraController? get controller => _controller;
  bool get isInitialized => _controller != null && _controller!.value.isInitialized;
  bool get isInitializing => _isInitializing;
  bool get hasMultipleCameras => _cameras.length > 1;
  String? get errorMessage => _errorMessage;
  String get activeCameraName =>
      (_cameras.isNotEmpty && _selectedCameraIndex < _cameras.length)
          ? _cameras[_selectedCameraIndex].name
          : 'Camera';

  Future<void> initialize() async {
    if (_isInitializing || _isDisposed) return;
    _isInitializing = true;
    _errorMessage = null;
    notifyListeners();

    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        _errorMessage = 'No camera detected on this Windows device';
        _isInitializing = false;
        notifyListeners();
        return;
      }

      // Prefer back camera if available, otherwise first available camera
      final backIdx = _cameras.indexWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
      );
      _selectedCameraIndex = backIdx >= 0 ? backIdx : 0;

      await _startCameraAt(_selectedCameraIndex);
    } catch (e) {
      _errorMessage = 'Camera initialization failed';
      debugPrint('[WindowsCameraManager] init error: $e');
    } finally {
      _isInitializing = false;
      if (!_isDisposed) notifyListeners();
    }
  }

  Future<void> _startCameraAt(int index) async {
    _scanTimer?.cancel();
    final oldController = _controller;
    _controller = null;
    if (!_isDisposed) notifyListeners();

    if (oldController != null) {
      try {
        await oldController.dispose();
      } catch (_) {}
    }

    if (_cameras.isEmpty || index < 0 || index >= _cameras.length || _isDisposed) {
      return;
    }

    final description = _cameras[index];
    final camController = CameraController(
      description,
      ResolutionPreset.medium,
      enableAudio: false,
    );

    try {
      await camController.initialize();
      if (_isDisposed) {
        await camController.dispose();
        return;
      }
      _controller = camController;
      _errorMessage = null;
      notifyListeners();
      _startQrScanLoop();
    } catch (e) {
      _errorMessage = 'Camera in use or unavailable';
      debugPrint('[WindowsCameraManager] start error: $e');
      try {
        await camController.dispose();
      } catch (_) {}
      if (!_isDisposed) notifyListeners();
    }
  }

  void _startQrScanLoop() {
    _scanTimer?.cancel();
    if (onQrDetected == null) return;
    _scanTimer = Timer.periodic(const Duration(milliseconds: 280), (_) {
      _scanCurrentFrame();
    });
  }

  Future<void> _scanCurrentFrame() async {
    if (_isDisposed || _isScanningFrame || !isInitialized || onQrDetected == null) {
      return;
    }
    _isScanningFrame = true;
    try {
      final boundary =
          previewRepaintKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null || !boundary.attached) {
        return;
      }

      final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
      final int w = image.width;
      final int h = image.height;
      final ByteData? rgbaData =
          await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgbaData == null) {
        image.dispose();
        return;
      }

      final Uint8List rgbaBytes = rgbaData.buffer.asUint8List();
      final String? qrText = await compute(_decodeQrInIsolate, {
        'bytes': rgbaBytes,
        'width': w,
        'height': h,
      });

      if (qrText != null && qrText.isNotEmpty && !_isDisposed) {
        final ByteData? pngData =
            await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        onQrDetected?.call(qrText, pngData?.buffer.asUint8List());
      } else {
        image.dispose();
      }
    } catch (_) {
      // Ignore transient frame capture errors
    } finally {
      _isScanningFrame = false;
    }
  }

  Future<Uint8List?> captureVerificationPhoto() async {
    try {
      await WidgetsBinding.instance.endOfFrame;
      final boundary =
          previewRepaintKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary != null && boundary.attached) {
        final ui.Image image = await boundary.toImage(pixelRatio: 1.25);
        final ByteData? pngData =
            await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        if (pngData != null) {
          return pngData.buffer.asUint8List();
        }
      }
    } catch (_) {}

    // Fallback to native takePicture if RepaintBoundary isn't ready
    if (isInitialized && _controller != null) {
      try {
        final XFile file = await _controller!.takePicture();
        final bytes = await file.readAsBytes();
        try {
          await File(file.path).delete();
        } catch (_) {}
        return bytes;
      } catch (_) {}
    }
    return null;
  }

  Future<void> switchCamera() async {
    if (_isInitializing || _isDisposed) return;
    if (_cameras.length <= 1) {
      // Re-enumerate in case a camera was plugged in or woken up
      await initialize();
      return;
    }
    _selectedCameraIndex = (_selectedCameraIndex + 1) % _cameras.length;
    await _startCameraAt(_selectedCameraIndex);
  }

  Future<void> toggleTorch() async {
    if (!isInitialized || _controller == null) return;
    try {
      _torchEnabled = !_torchEnabled;
      await _controller!.setFlashMode(
        _torchEnabled ? FlashMode.torch : FlashMode.off,
      );
      notifyListeners();
    } catch (_) {
      // Many Windows webcams don't have a hardware torch LED; ignore gracefully
      _torchEnabled = false;
    }
  }

  Future<void> stop() async {
    _scanTimer?.cancel();
    final old = _controller;
    _controller = null;
    if (!_isDisposed) notifyListeners();
    if (old != null) {
      try {
        await old.dispose();
      } catch (_) {}
    }
  }

  Future<void> start() async {
    if (_cameras.isEmpty) {
      await initialize();
    } else {
      await _startCameraAt(_selectedCameraIndex);
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _scanTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }
}

