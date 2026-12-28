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
        title: const Text('ShyamCCTV • Jai Shree Shyam'),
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
              'Is phone ka role chunein:',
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
                'CAMERA MODE (Dukaan Wala Phone)',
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
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 18),
                backgroundColor: Colors.blueAccent,
                foregroundColor: Colors.white,
              ),
              icon: const Icon(Icons.tv),
              label: const Text(
                'VIEWER MODE (Live Dekhne Ke Liye)',
                style: TextStyle(fontSize: 16),
              ),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ViewerModeScreen()),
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
  Timer? _loopTimer;
  String _statusText = 'Camera shuru ho raha hai...';

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    _initCamera();
  }

  Future<void> _initCamera() async {
    await [Permission.camera, Permission.microphone, Permission.storage].request();
    if (cameras.isEmpty) {
      setState(() => _statusText = 'Koi camera nahi mila!');
      return;
    }

    _controller = CameraController(
      cameras[0],
      ResolutionPreset.medium,
      enableAudio: true,
    );
    await _controller!.initialize();
    if (!mounted) return;
    setState(() => _statusText = 'Ready to Record');
    _startLoopRecording();
  }

  Future<String> _getSaveDirectory() async {
    final dir = await getExternalStorageDirectory();
    final cctvDir = Directory('${dir!.path}/ShyamCCTV_Recordings');
    if (!await cctvDir.exists()) {
      await cctvDir.create(recursive: true);
    }
    return cctvDir.path;
  }

  Future<void> _startLoopRecording() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    await _controller!.startVideoRecording();
    setState(() {
      _isRecording = true;
      _statusText = 'Recording chal rahi hai (Phone memory mein)...';
    });

    _loopTimer = Timer.periodic(const Duration(minutes: 5), (timer) async {
      if (_isRecording) {
        await _saveClip();
        await _controller!.startVideoRecording();
      }
    });
  }

  Future<void> _saveClip() async {
    if (_controller == null || !_controller!.value.isRecordingVideo) return;
    final XFile file = await _controller!.stopVideoRecording();
    final savePath = await _getSaveDirectory();
    final timestamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')[0];
    final newFile = File('$savePath/ShyamCCTV_$timestamp.mp4');
    await File(file.path).copy(newFile.path);
    setState(() => _statusText = 'Saved: ShyamCCTV_$timestamp.mp4');
  }

  Future<void> _stopRecording() async {
    _loopTimer?.cancel();
    await _saveClip();
    setState(() => _isRecording = false);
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
              'ShyamCCTV Recording ON...\nScreen wapas lane ke liye Double Tap karein',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white24),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('ShyamCCTV Camera Mode')),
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
              children: [
                Text(_statusText, style: const TextStyle(color: Colors.greenAccent)),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    ElevatedButton.icon(
                      onPressed: _isRecording ? _stopRecording : _startLoopRecording,
                      icon: Icon(_isRecording ? Icons.stop : Icons.fiber_manual_record),
                      label: Text(_isRecording ? 'Stop & Save' : 'Start'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _isRecording ? Colors.red : Colors.green,
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => setState(() => _dimScreen = true),
                      icon: const Icon(Icons.brightness_low),
                      label: const Text('Black Screen'),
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

class ViewerModeScreen extends StatelessWidget {
  const ViewerModeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('ShyamCCTV Viewer Mode')),
      body: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.wifi_tethering, size: 64, color: Colors.amber),
            const SizedBox(height: 16),
            const Text(
              'Live Connection (Firebase / WebRTC Setup)',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            const Text(
              'Dukaan wale phone ki recording ShyamCCTV_Recordings folder mein safe ho rahi hai.\n\nAgle step mein Firebase key jod kar live stream chalu karein.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 24),
            TextField(
              decoration: InputDecoration(
                labelText: 'Shop Camera Room ID',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                hintText: 'e.g., SHYAM-SHOP-01',
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: () {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Firebase Signaling setup karne ke baad Live Video chalega!')),
                );
              },
              child: const Text('Connect Live Camera'),
            ),
          ],
        ),
      ),
    );
  }
}
