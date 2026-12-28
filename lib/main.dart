import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

List<CameraDescription> cameras = [];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  cameras = await availableCameras();
  runApp(const ShyamCCTVApp());
}

class ShyamCCTVApp extends StatelessWidget {
  const ShyamCCTVApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ShyamCCTV',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.amber,
          brightness: Brightness.dark,
        ),
      ),
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ShyamCCTV • जय श्री श्याम'),
        centerTitle: true,
      ),
      body: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Icon(Icons.videocam_rounded, size: 80, color: Colors.amber),
            const SizedBox(height: 16),
            const Text(
              'इस फ़ोन का काम चुनें:',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 32),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 18),
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              icon: const Icon(Icons.camera_alt),
              label: const Text(
                'कैमरा मोड (दुकान वाला फ़ोन)',
                style: TextStyle(fontSize: 16),
              ),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const CameraModeScreen()),
                );
              },
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
              ),
              icon: const Icon(Icons.live_tv),
              label: const Text(
                'लाइव मोड (अगले चरण में जुड़ेगा)',
                style: TextStyle(fontSize: 15),
              ),
              onPressed: () {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'रिकॉर्डिंग अलग रखी गई है। लाइव मोड अगले चरण में जोड़ेंगे।',
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class CameraModeScreen extends StatefulWidget {
  const CameraModeScreen({super.key});

  @override
  State<CameraModeScreen> createState() => _CameraModeScreenState();
}

class _CameraModeScreenState extends State<CameraModeScreen> {
  CameraController? _controller;
  bool _isRecording = false;
  bool _dimScreen = false;
  bool _motionSensorOn = false;
  Timer? _loopTimer;
  String _statusText = 'कैमरा शुरू हो रहा है...';
  String _lastSavedPath = '';

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    _initCamera();
  }

  Future<void> _initCamera() async {
    await [
      Permission.camera,
      Permission.microphone,
      Permission.videos,
      Permission.storage,
    ].request();

    if (cameras.isEmpty) {
      setState(() => _statusText = 'कोई कैमरा नहीं मिला!');
      return;
    }

    _controller = CameraController(
      cameras[0],
      ResolutionPreset.medium,
      enableAudio: true,
    );
    await _controller!.initialize();
    if (!mounted) return;
    setState(() => _statusText = 'रिकॉर्डिंग के लिए तैयार');
    _startLoopRecording();
  }

  Future<Directory> _getPublicSaveDir() async {
    final publicDir =
        Directory('/storage/emulated/0/Movies/ShyamCCTV_Recordings');
    try {
      if (!await publicDir.exists()) {
        await publicDir.create(recursive: true);
      }
      return publicDir;
    } catch (_) {
      final fallback = await getExternalStorageDirectory();
      final dir = Directory('${fallback!.path}/ShyamCCTV_Recordings');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    }
  }

  Future<void> _startLoopRecording() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    if (_controller!.value.isRecordingVideo) return;

    await _controller!.startVideoRecording();
    setState(() {
      _isRecording = true;
      _statusText = 'लगातार रिकॉर्डिंग चालू है...';
    });

    _loopTimer?.cancel();
    _loopTimer = Timer.periodic(const Duration(minutes: 5), (timer) async {
      if (_isRecording) {
        await _saveCurrentClip();
        if (!_controller!.value.isRecordingVideo) {
          await _controller!.startVideoRecording();
        }
      }
    });
  }

  Future<void> _saveCurrentClip() async {
    if (_controller == null || !_controller!.value.isRecordingVideo) return;

    final XFile tempFile = await _controller!.stopVideoRecording();
    final saveDir = await _getPublicSaveDir();
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')[0];
    final targetFile = File('${saveDir.path}/ShyamCCTV_$stamp.mp4');

    await File(tempFile.path).copy(targetFile.path);
    try {
      await File(tempFile.path).delete();
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _lastSavedPath = targetFile.path;
      _statusText = 'सेव हो गया: Movies/ShyamCCTV_Recordings';
    });
  }

  Future<void> _stopAndSave() async {
    _loopTimer?.cancel();
    await _saveCurrentClip();
    if (!mounted) return;
    setState(() {
      _isRecording = false;
      _statusText = 'रिकॉर्डिंग रोकी गई और सेव हो गई।';
    });
  }

  @override
  void dispose() {
    _loopTimer?.cancel();
    _controller?.dispose();
    WakelockPlus.disable();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_dimScreen) {
      return GestureDetector(
        onDoubleTap: () => setState(() => _dimScreen = false),
        child: const Scaffold(
          backgroundColor: Colors.black,
          body: Center(
            child: Text(
              'श्याम सीसीटीवी रिकॉर्डिंग चालू है\nस्क्रीन वापस लाने के लिए डबल टैप करें',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white24),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('कैमरा रिकॉर्डिंग मोड'),
        actions: [
          Row(
            children: [
              const Text('मोशन', style: TextStyle(fontSize: 13)),
              Switch(
                value: _motionSensorOn,
                onChanged: (val) {
                  setState(() {
                    _motionSensorOn = val;
                    _statusText = val
                        ? 'मोशन सेंसर विकल्प चालू (आगे के अपडेट में सक्रिय)'
                        : 'लगातार रिकॉर्डिंग चालू है...';
                  });
                },
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _controller != null && _controller!.value.isInitialized
                ? CameraPreview(_controller!)
                : Center(child: Text(_statusText)),
          ),
          Container(
            padding: const EdgeInsets.all(16),
            color: Colors.black87,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _statusText,
                  style: const TextStyle(color: Colors.greenAccent),
                ),
                if (_lastSavedPath.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    _lastSavedPath,
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    ElevatedButton.icon(
                      onPressed: _isRecording ? _stopAndSave : _startLoopRecording,
                      icon: Icon(
                        _isRecording ? Icons.stop : Icons.fiber_manual_record,
                      ),
                      label: Text(_isRecording ? 'रोकें और सेव करें' : 'शुरू करें'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor:
                            _isRecording ? Colors.red : Colors.green,
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => setState(() => _dimScreen = true),
                      icon: const Icon(Icons.brightness_low),
                      label: const Text('काली स्क्रीन'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
