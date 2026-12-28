import 'dart:async';
import 'dart:convert';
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
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

const String kFirebaseDbUrl =
    'https://shyam-cctv-d462a-default-rtdb.asia-southeast1.firebasedatabase.app';

const Map<String, dynamic> kFreeRtcConfig = {
  'iceServers': [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
    {'urls': 'stun:stun2.l.google.com:19302'},
  ],
};

List<CameraDescription> cameras = [];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  cameras = await availableCameras();
  try {
    await Firebase.initializeApp();
    if (FirebaseAuth.instance.currentUser == null) {
      await FirebaseAuth.instance.signInAnonymously();
    }
  } catch (_) {}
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

class FirebaseSignaling {
  static Future<String?> _idToken() async {
    User? user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      try {
        final cred = await FirebaseAuth.instance.signInAnonymously();
        user = cred.user;
      } catch (_) {
        return null;
      }
    }
    return user?.getIdToken();
  }

  static Future<Uri> _uri(String path) async {
    final token = await _idToken();
    final clean = path.startsWith('/') ? path.substring(1) : path;
    final authQuery = token != null ? '?auth=$token' : '';
    return Uri.parse('$kFirebaseDbUrl/$clean.json$authQuery');
  }

  static Future<bool> putJson(String path, Object data) async {
    final res = await http.put(
      await _uri(path),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(data),
    );
    return res.statusCode >= 200 && res.statusCode < 300;
  }

  static Future<bool> postJson(String path, Object data) async {
    final res = await http.post(
      await _uri(path),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(data),
    );
    return res.statusCode >= 200 && res.statusCode < 300;
  }

  static Future?> getJson(String path) async {
    final res = await http.get(await _uri(path));
    if (res.statusCode != 200 || res.body == 'null') return null;
    final decoded = jsonDecode(res.body);
    if (decoded is Map<String, dynamic>) return decoded;
    return null;
  }

  static Future<String?> getString(String path) async {
    final res = await http.get(await _uri(path));
    if (res.statusCode != 200 || res.body == 'null') return null;
    final decoded = jsonDecode(res.body);
    return decoded is String ? decoded : null;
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
  bool _livePublishing = false;

  late final String _inviteToken;
  late final String _sessionId;
  String? _approvedViewerUid;
  final Set<String> _handledRequests = {};

  Timer? _loopTimer;
  Timer? _motionIdleTimer;
  Timer? _signalPollTimer;
  Uint8List? _previousSample;
  DateTime _lastFrameCheck = DateTime.fromMillisecondsSinceEpoch(0);

  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  final Set<String> _pushedCameraCandidates = {};

  String _statusText = 'Starting camera...';
  String _lastSavedPath = '';

  @override
  void initState() {
    super.initState();
    _inviteToken = _generateHexToken32();
    _sessionId = 'sess_${DateTime.now().millisecondsSinceEpoch}';
    WakelockPlus.enable();
    _initInviteAndCamera();
  }

  String _generateHexToken32() {
    final rnd = Random.secure();
    final buf = StringBuffer();
    for (int i = 0; i < 32; i++) {
      buf.write(rnd.nextInt(16).toRadixString(16));
    }
    return buf.toString();
  }

  Future<void> _initInviteAndCamera() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      final expiresAt =
          DateTime.now().millisecondsSinceEpoch + (24 * 3600 * 1000);
      await FirebaseSignaling.putJson('pairingInvites/$_inviteToken', {
        'cameraUid': uid,
        'expiresAt': expiresAt,
        'status': 'waiting',
      });
    }
    await _initCamera();
    _startRequestWatcher();
  }

  void _startRequestWatcher() {
    _signalPollTimer?.cancel();
    _signalPollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final reqs =
          await FirebaseSignaling.getJson('pairingRequests/$_inviteToken');
      if (reqs == null || !mounted) return;

      for (final entry in reqs.entries) {
        final viewerUid = entry.key;
        if (_handledRequests.contains(viewerUid)) continue;
        if (entry.value is! Map<String, dynamic>) continue;
        final data = entry.value as Map<String, dynamic>;
        final status = data['status'] as String?;
        final requestedAt = data['requestedAt'];

        if (status == 'approval_pending' && requestedAt is int) {
          _handledRequests.add(viewerUid);
          await _showApprovalDialog(viewerUid, requestedAt);
        } else if (status == 'approved') {
          _handledRequests.add(viewerUid);
          _approvedViewerUid = viewerUid;
        }
      }
    });
  }

  Future<void> _showApprovalDialog(String viewerUid, int requestedAt) async {
    if (!mounted) return;
    final approved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Viewer Pair Request'),
        content: Text('Allow viewer ($viewerUid) to watch live?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Reject'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Approve'),
          ),
        ],
      ),
    );

    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    final decision = approved == true ? 'approved' : 'rejected';
    await FirebaseSignaling.putJson('pairingRequests/$_inviteToken/$viewerUid', {
      'viewerUid': viewerUid,
      'status': decision,
      'requestedAt': requestedAt,
      'reviewedAt': DateTime.now().millisecondsSinceEpoch,
    });

    if (approved == true) {
      _approvedViewerUid = viewerUid;
      if (mounted) {
        setState(() => _statusText = 'Viewer approved. Tap Live icon.');
      }
    }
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
                  data: _inviteToken,
                  version: QrVersions.auto,
                  size: 190,
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Token: ${_inviteToken.substring(0, 10)}...',
              style: const TextStyle(fontSize: 12),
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

  Future<void> _toggleLiveBroadcast() async {
    if (_livePublishing) {
      await _stopLiveBroadcast();
      return;
    }

    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      setState(() => _statusText = 'Auth not ready');
      return;
    }

    try {
      setState(() {
        _livePublishing = true;
        _statusText = 'Starting WebRTC session...';
      });

      final now = DateTime.now().millisecondsSinceEpoch;
      final sessionPath = 'webrtcSessions/$_inviteToken/sessions/$_sessionId';
      await FirebaseSignaling.putJson(
        'webrtcSessions/$_inviteToken/currentSessionId',
        _sessionId,
      );
      await FirebaseSignaling.putJson(sessionPath, {
        'sessionId': _sessionId,
        'createdAt': now,
      });

      _localStream = await navigator.mediaDevices.getUserMedia({
        'video': {'facingMode': 'environment', 'width': 640, 'height': 480},
        'audio': true,
      });

      _peerConnection = await createPeerConnection(kFreeRtcConfig);
      for (final track in _localStream!.getTracks()) {
        await _peerConnection!.addTrack(track, _localStream!);
      }

      _peerConnection!.onIceCandidate = (RTCIceCandidate candidate) async {
        if (candidate.candidate == null) return;
        final sdpMid = candidate.sdpMid ?? '';
        final sdpMLineIndex = candidate.sdpMLineIndex ?? 0;
        final key = '$sdpMid:$sdpMLineIndex:${candidate.candidate}';
        if (_pushedCameraCandidates.add(key)) {
          await FirebaseSignaling.postJson('$sessionPath/cameraCandidates', {
            'sdpMid': sdpMid,
            'sdpMLineIndex': sdpMLineIndex,
            'candidate': candidate.candidate,
            'senderUid': uid,
          });
        }
      };

      final offer = await _peerConnection!.createOffer();
      await _peerConnection!.setLocalDescription(offer);
      await FirebaseSignaling.putJson('$sessionPath/offer', {
        'type': 'offer',
        'sdp': offer.sdp,
        'senderUid': uid,
        'createdAt': DateTime.now().millisecondsSinceEpoch,
      });

      final Set<String> seenViewerCandidates = {};
      bool answerApplied = false;

      _signalPollTimer?.cancel();
      _signalPollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
        if (!_livePublishing || _peerConnection == null) return;

        final reqs =
            await FirebaseSignaling.getJson('pairingRequests/$_inviteToken');
        if (reqs != null) {
          for (final entry in reqs.entries) {
            final vUid = entry.key;
            if (_handledRequests.contains(vUid)) continue;
            if (entry.value is Map<String, dynamic>) {
              final d = entry.value as Map<String, dynamic>;
              if (d['status'] == 'approval_pending' && d['requestedAt'] is int) {
                _handledRequests.add(vUid);
                await _showApprovalDialog(vUid, d['requestedAt'] as int);
              }
            }
          }
        }

        if (!answerApplied) {
          final answerMap =
              await FirebaseSignaling.getJson('$sessionPath/answer');
          if (answerMap != null && answerMap['sdp'] != null) {
            await _peerConnection!.setRemoteDescription(
              RTCSessionDescription(
                answerMap['sdp'] as String,
                answerMap['type'] as String? ?? 'answer',
              ),
            );
            answerApplied = true;
            if (mounted) {
              setState(() => _statusText = 'Viewer connected (Live)');
            }
          }
        }

        final candidates =
            await FirebaseSignaling.getJson('$sessionPath/viewerCandidates');
        if (candidates != null) {
          for (final entry in candidates.entries) {
            if (seenViewerCandidates.add(entry.key) &&
                entry.value is Map<String, dynamic>) {
              final c = entry.value as Map<String, dynamic>;
              await _peerConnection!.addCandidate(
                RTCIceCandidate(
                  c['candidate'] as String? ?? '',
                  c['sdpMid'] as String? ?? '',
                  c['sdpMLineIndex'] as int? ?? 0,
                ),
              );
            }
          }
        }
      });
    } catch (e) {
      await _stopLiveBroadcast();
      if (mounted) {
        setState(() => _statusText = 'Live error: $e');
      }
    }
  }

  Future<void> _stopLiveBroadcast() async {
    _pushedCameraCandidates.clear();
    try {
      await _peerConnection?.close();
    } catch (_) {}
    _peerConnection = null;

    try {
      _localStream?.getTracks().forEach((t) => t.stop());
      await _localStream?.dispose();
    } catch (_) {}
    _localStream = null;

    if (mounted) {
      setState(() {
        _livePublishing = false;
        _statusText = 'Live stopped (recording safe)';
      });
    }
    _startRequestWatcher();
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

