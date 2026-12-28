import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:video_player/video_player.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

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
        title: const Text('ShyamCCTV'),
        centerTitle: true,
      ),
      body: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Icon(Icons.videocam_rounded, size: 60, color: Colors.amber),
            const SizedBox(height: 10),
            const Text(
              'Select Mode',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 22),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 12),
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              icon: const Icon(Icons.camera_alt, size: 20),
              label: const Text('Camera Mode', style: TextStyle(fontSize: 15)),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const CameraModeScreen()),
                );
              },
            ),
            const SizedBox(height: 10),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 12),
                backgroundColor: Colors.amber.shade700,
                foregroundColor: Colors.black,
              ),
              icon: const Icon(Icons.video_library, size: 20),
              label: const Text(
                'Playback',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const PlaybackListScreen()),
                );
              },
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              icon: const Icon(Icons.qr_code_scanner, size: 20),
              label: const Text(
                'Live Pair (QR Scan)',
                style: TextStyle(fontSize: 14),
              ),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ViewerPairScreen()),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

Future<Directory> getShyamSaveDirectory() async {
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
  bool _isStreamingFrames = false;
  bool _isBusyWithClip = false;

  late final String _roomId;
  Timer? _loopTimer;
  Timer? _motionIdleTimer;
  Uint8List? _previousSample;
  DateTime _lastFrameCheck = DateTime.fromMillisecondsSinceEpoch(0);

  String _statusText = 'Starting camera...';
  String _lastSavedPath = '';

  @override
  void initState() {
    super.initState();
    _roomId = _generateRoomId();
    WakelockPlus.enable();
    _initCamera();
  }

  String _generateRoomId() {
    final rnd = Random();
    final numPart = 100000 + rnd.nextInt(900000);
    return 'SHYAM-$numPart';
  }

  void _showQrDialog() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Shop Camera QR'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 210,
              height: 210,
              child: Container(
                color: Colors.white,
                padding: const EdgeInsets.all(8),
                child: QrImageView(
                  data: _roomId,
                  version: QrVersions.auto,
                  size: 190,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Room ID: $_roomId',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            const Text(
              'Scan this in Live Pair (QR Scan) on viewer phone.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _initCamera() async {
    await [
      Permission.camera,
      Permission.microphone,
      Permission.videos,
      Permission.storage,
    ].request();

    if (cameras.isEmpty) {
      setState(() => _statusText = 'No camera found!');
      return;
    }

    _controller = CameraController(
      cameras[0],
      ResolutionPreset.medium,
      enableAudio: true,
    );
    await _controller!.initialize();
    if (!mounted) return;
    setState(() => _statusText = 'Ready to record');
    await _startContinuousLoop();
  }

  Future<void> _startContinuousLoop() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    if (_isBusyWithClip) return;

    if (!_controller!.value.isRecordingVideo) {
      await _controller!.startVideoRecording();
    }

    setState(() {
      _isRecording = true;
      _statusText = _motionSensorOn
          ? 'Motion sensor ON - recording on motion'
          : 'Continuous recording active...';
    });

    _loopTimer?.cancel();
    _loopTimer = Timer.periodic(const Duration(minutes: 5), (timer) async {
      if (_isRecording && !_motionSensorOn) {
        await _saveCurrentClip(restartAfter: true);
      }
    });
  }

  Future<void> _toggleMotionSensor(bool enabled) async {
    setState(() {
      _motionSensorOn = enabled;
      _previousSample = null;
    });

    if (enabled) {
      await _startMotionDetectionStream();
    } else {
      await _stopMotionDetectionStream();
      _motionIdleTimer?.cancel();
      await _startContinuousLoop();
    }
  }

  Future<void> _startMotionDetectionStream() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    if (_isStreamingFrames) return;

    _loopTimer?.cancel();

    try {
      if (_controller!.value.isRecordingVideo) {
        await _saveCurrentClip(restartAfter: false);
      }

      _isStreamingFrames = true;
      setState(() {
        _isRecording = false;
        _statusText = 'Motion sensor active - waiting...';
      });

      await _controller!.startImageStream((CameraImage image) async {
        if (!_motionSensorOn || _isBusyWithClip) return;

        final now = DateTime.now();
        if (now.difference(_lastFrameCheck).inMilliseconds < 600) return;
        _lastFrameCheck = now;

        final sample = _buildFrameSample(image);
        if (sample.isEmpty) return;

        if (_previousSample != null) {
          final diffScore = _calculateDiff(_previousSample!, sample);
          if (diffScore > 14.0) {
            await _onMotionDetected();
          }
        }
        _previousSample = sample;
      });
    } catch (_) {
      _isStreamingFrames = false;
      await _startContinuousLoop();
    }
  }

  Future<void> _stopMotionDetectionStream() async {
    if (!_isStreamingFrames || _controller == null) return;
    try {
      await _controller!.stopImageStream();
    } catch (_) {}
    _isStreamingFrames = false;
  }

  Uint8List _buildFrameSample(CameraImage image) {
    final plane = image.planes.first;
    final bytes = plane.bytes;
    final step = (bytes.length ~/ 400).clamp(1, 500);
    final sampled = <int>[];
    for (int i = 0; i < bytes.length && sampled.length < 400; i += step) {
      sampled.add(bytes[i]);
    }
    return Uint8List.fromList(sampled);
  }

  double _calculateDiff(Uint8List a, Uint8List b) {
    final len = a.length < b.length ? a.length : b.length;
    if (len == 0) return 0;
    double sum = 0;
    for (int i = 0; i < len; i++) {
      sum += (a[i] - b[i]).abs();
    }
    return sum / len;
  }

  Future<void> _onMotionDetected() async {
    _motionIdleTimer?.cancel();
    _motionIdleTimer = Timer(const Duration(seconds: 15), () async {
      if (_motionSensorOn && _isRecording && !_isBusyWithClip) {
        await _saveCurrentClip(restartAfter: false);
        if (mounted) {
          setState(() {
            _isRecording = false;
            _statusText = 'Motion stopped, clip saved.';
          });
        }
      }
    });

    if (_isRecording || _isBusyWithClip || _controller == null) return;

    _isBusyWithClip = true;
    try {
      if (_isStreamingFrames) {
        await _controller!.stopImageStream();
        _isStreamingFrames = false;
      }
      if (!_controller!.value.isRecordingVideo) {
        await _controller!.startVideoRecording();
      }
      if (mounted) {
        setState(() {
          _isRecording = true;
          _statusText = 'Motion detected! Recording...';
        });
      }
    } finally {
      _isBusyWithClip = false;
    }
  }

  Future<void> _saveCurrentClip({required bool restartAfter}) async {
    if (_controller == null || !_controller!.value.isRecordingVideo) return;
    if (_isBusyWithClip) return;

    _isBusyWithClip = true;
    try {
      final XFile tempFile = await _controller!.stopVideoRecording();
      final saveDir = await getShyamSaveDirectory();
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
        _statusText = 'Saved: Movies/ShyamCCTV_Recordings';
      });

      if (restartAfter && _isRecording) {
        await _controller!.startVideoRecording();
      }
    } finally {
      _isBusyWithClip = false;
    }
  }

  Future<void> _stopAndSave() async {
    _loopTimer?.cancel();
    _motionIdleTimer?.cancel();
    await _stopMotionDetectionStream();
    await _saveCurrentClip(restartAfter: false);

    if (!mounted) return;
    setState(() {
      _motionSensorOn = false;
      _isRecording = false;
      _statusText = 'Recording stopped and saved.';
    });
  }

  @override
  void dispose() {
    _loopTimer?.cancel();
    _motionIdleTimer?.cancel();
    if (_isStreamingFrames) {
      _controller?.stopImageStream().catchError((_) {});
    }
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
              'ShyamCCTV Recording Active\nDouble tap to restore screen',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white24),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Camera Mode'),
        actions: [
          IconButton(
            icon: const Icon(Icons.qr_code_2),
            tooltip: 'QR Code',
            onPressed: _showQrDialog,
          ),
          IconButton(
            icon: const Icon(Icons.video_library),
            tooltip: 'Playback',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const PlaybackListScreen()),
              );
            },
          ),
          Switch(
            value: _motionSensorOn,
            onChanged: _toggleMotionSensor,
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
            padding: const EdgeInsets.all(14),
            color: Colors.black87,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Room: $_roomId - $_statusText',
                  style: const TextStyle(color: Colors.greenAccent, fontSize: 13),
                ),
                if (_lastSavedPath.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    _lastSavedPath,
                    style: const TextStyle(fontSize: 11, color: Colors.white70),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    ElevatedButton.icon(
                      onPressed:
                          _isRecording ? _stopAndSave : _startContinuousLoop,
                      icon: Icon(
                        _isRecording ? Icons.stop : Icons.fiber_manual_record,
                        size: 18,
                      ),
                      label:
                          Text(_isRecording ? 'Stop & Save' : 'Start'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor:
                            _isRecording ? Colors.red : Colors.green,
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => setState(() => _dimScreen = true),
                      icon: const Icon(Icons.brightness_low, size: 18),
                      label: const Text('Dim Screen'),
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

class ViewerPairScreen extends StatefulWidget {
  const ViewerPairScreen({super.key});

  @override
  State<ViewerPairScreen> createState() => _ViewerPairScreenState();
}

class _ViewerPairScreenState extends State<ViewerPairScreen> {
  String? _pairedRoomId;
  bool _scannedOnce = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Live Pair (QR Scan)')),
      body: Column(
        children: [
          Expanded(
            flex: 3,
            child: MobileScanner(
              onDetect: (capture) {
                if (_scannedOnce) return;
                final raw = capture.barcodes.firstOrNull?.rawValue;
                if (raw != null && raw.trim().isNotEmpty) {
                  setState(() {
                    _pairedRoomId = raw.trim();
                    _scannedOnce = true;
                  });
                }
              },
            ),
          ),
          Expanded(
            flex: 2,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(18),
              color: Colors.black87,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    _pairedRoomId == null
                        ? 'Scan QR code from shop phone'
                        : 'Paired: $_pairedRoomId',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: _pairedRoomId == null
                          ? Colors.amber
                          : Colors.greenAccent,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Live streaming signaling will connect in the next step.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                  const SizedBox(height: 12),
                  if (_pairedRoomId != null)
                    OutlinedButton.icon(
                      onPressed: () => setState(() {
                        _pairedRoomId = null;
                        _scannedOnce = false;
                      }),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Scan Again'),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
class PlaybackListScreen extends StatefulWidget {
  const PlaybackListScreen({super.key});

  @override
  State<PlaybackListScreen> createState() => _PlaybackListScreenState();
}

class _PlaybackListScreenState extends State<PlaybackListScreen> {
  List<File> _videos = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadVideos();
  }

  Future<void> _loadVideos() async {
    setState(() => _loading = true);
    final dir = await getShyamSaveDirectory();
    if (!await dir.exists()) {
      setState(() {
        _videos = [];
        _loading = false;
      });
      return;
    }

    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.mp4'))
        .toList();

    files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));

    if (!mounted) return;
    setState(() {
      _videos = files;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Playback - Saved Recordings'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadVideos,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _videos.isEmpty
              ? const Center(
                  child: Text(
                    'No recordings found.\nMovies/ShyamCCTV_Recordings is empty.',
                    textAlign: TextAlign.center,
                  ),
                )
              : ListView.separated(
                  itemCount: _videos.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final file = _videos[index];
                    final name = file.path.split('/').last;
                    final sizeMb =
                        (file.lengthSync() / (1024 * 1024)).toStringAsFixed(1);
                    return ListTile(
                      leading: const Icon(
                        Icons.play_circle_fill,
                        color: Colors.amber,
                        size: 36,
                      ),
                      title: Text(name),
                      subtitle: Text('$sizeMb MB'),
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => VideoPlayerScreen(videoFile: file),
                          ),
                        );
                      },
                    );
                  },
                ),
    );
  }
}

class VideoPlayerScreen extends StatefulWidget {
  final File videoFile;
  const VideoPlayerScreen({super.key, required this.videoFile});

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  late VideoPlayerController _controller;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.file(widget.videoFile)
      ..initialize().then((_) {
        if (!mounted) return;
        setState(() => _ready = true);
        _controller.play();
      });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.videoFile.path.split('/').last;
    return Scaffold(
      appBar: AppBar(title: Text(name)),
      body: Center(
        child: _ready
            ? AspectRatio(
                aspectRatio: _controller.value.aspectRatio,
                child: VideoPlayer(_controller),
              )
            : const CircularProgressIndicator(),
      ),
      floatingActionButton: _ready
          ? FloatingActionButton(
              onPressed: () {
                setState(() {
                  if (_controller.value.isPlaying) {
                    _controller.pause();
                  } else {
                    _controller.play();
                  }
                });
              },
              child: Icon(
                _controller.value.isPlaying ? Icons.pause : Icons.play_arrow,
              ),
            )
          : null,
    );
  }
}

