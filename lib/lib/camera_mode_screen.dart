import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'firebase_signaling.dart';
import 'main.dart';
import 'playback_screen.dart';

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
  bool _checkingRequests = false;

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
    User? user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      try {
        final cred = await FirebaseAuth.instance.signInAnonymously();
        user = cred.user;
      } catch (_) {
        user = null;
      }
    }

    final uid = user?.uid;
    if (uid != null) {
      final expiresAt =
          DateTime.now().millisecondsSinceEpoch + (24 * 3600 * 1000);
      final ok = await FirebaseSignaling.putJson(
        'pairingInvites/$_inviteToken',
        {
          'cameraUid': uid,
          'expiresAt': expiresAt,
          'status': 'waiting',
        },
      );
      if (!ok && mounted) {
        setState(
            () => _statusText = 'Invite publish failed (check rules/auth)');
      }
    } else if (mounted) {
      setState(() => _statusText = 'Auth unavailable (local recording only)');
    }

    await _initCamera();
    _startRequestWatcher();
  }

  void _startRequestWatcher() {
    _signalPollTimer?.cancel();
    _signalPollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (_checkingRequests || !mounted) return;
      if (FirebaseAuth.instance.currentUser == null) return;

      _checkingRequests = true;
      try {
        final reqs =
            await FirebaseSignaling.getJson('pairingRequests/$_inviteToken');
        if (reqs == null || !mounted) return;

        for (final entry in reqs.entries) {
          final viewerUid = entry.key;
          if (_handledRequests.contains(viewerUid)) continue;

          final rawValue = entry.value;
          if (rawValue is! Map) continue;
          final data = Map<String, dynamic>.from(rawValue);

          final status = data['status'] as String?;
          final requestedAtRaw = data['requestedAt'];
          final requestedAt =
              requestedAtRaw is num ? requestedAtRaw.toInt() : null;

          if (status == 'approval_pending' && requestedAt != null) {
            _handledRequests.add(viewerUid);
            await _showApprovalDialog(viewerUid, requestedAt);
          } else if (status == 'approved') {
            _handledRequests.add(viewerUid);
            if (mounted) {
              setState(() => _approvedViewerUid = viewerUid);
            } else {
              _approvedViewerUid = viewerUid;
            }
          } else if (status == 'rejected') {
            _handledRequests.add(viewerUid);
          }
        }
      } catch (_) {
      } finally {
        _checkingRequests = false;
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
            if (entry.value is Map) {
              final d = Map<String, dynamic>.from(entry.value as Map);
              if (d['status'] == 'approval_pending' && d['requestedAt'] is num) {
                _handledRequests.add(vUid);
                await _showApprovalDialog(
                  vUid,
                  (d['requestedAt'] as num).toInt(),
                );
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
            if (seenViewerCandidates.add(entry.key) && entry.value is Map) {
              final c = Map<String, dynamic>.from(entry.value as Map);
              await _peerConnection!.addCandidate(
                RTCIceCandidate(
                  c['candidate'] as String? ?? '',
                  c['sdpMid'] as String? ?? '',
                  (c['sdpMLineIndex'] as num?)?.toInt() ?? 0,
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
    try {
      final camStatus = await Permission.camera.request();
      await Permission.microphone.request();

      if (!camStatus.isGranted) {
        if (mounted) {
          setState(() =>
              _statusText = 'Camera permission denied. Allow in Settings.');
        }
        return;
      }

      if (cameras.isEmpty) {
        cameras = await availableCameras();
      }
      if (cameras.isEmpty) {
        if (mounted) setState(() => _statusText = 'No camera found!');
        return;
      }

      final controller = CameraController(
        cameras[0],
        ResolutionPreset.medium,
        enableAudio: true,
      );
      _controller = controller;
      await controller.initialize();

      if (!mounted) return;
      setState(() => _statusText = 'Ready to record');
      await _startContinuousLoop();
    } catch (e) {
      if (mounted) {
        setState(() => _statusText = 'Camera error: $e');
      }
    }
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
    _signalPollTimer?.cancel();
    _peerConnection?.close().catchError((_) {});
    _localStream?.dispose().catchError((_) {});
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
            icon: Icon(
              _livePublishing ? Icons.sensors : Icons.sensors_off,
              color: _livePublishing ? Colors.greenAccent : null,
            ),
            tooltip: 'Live Broadcast',
            onPressed: _toggleLiveBroadcast,
          ),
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
      import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'firebase_signaling.dart';
import 'main.dart';
import 'playback_screen.dart';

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
  bool _checkingRequests = false;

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
    User? user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      try {
        final cred = await FirebaseAuth.instance.signInAnonymously();
        user = cred.user;
      } catch (_) {
        user = null;
      }
    }

    final uid = user?.uid;
    if (uid != null) {
      final expiresAt =
          DateTime.now().millisecondsSinceEpoch + (24 * 3600 * 1000);
      final ok = await FirebaseSignaling.putJson(
        'pairingInvites/$_inviteToken',
        {
          'cameraUid': uid,
          'expiresAt': expiresAt,
          'status': 'waiting',
        },
      );
      if (!ok && mounted) {
        setState(
            () => _statusText = 'Invite publish failed (check rules/auth)');
      }
    } else if (mounted) {
      setState(() => _statusText = 'Auth unavailable (local recording only)');
    }

    await _initCamera();
    _startRequestWatcher();
  }

  void _startRequestWatcher() {
    _signalPollTimer?.cancel();
    _signalPollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (_checkingRequests || !mounted) return;
      if (FirebaseAuth.instance.currentUser == null) return;

      _checkingRequests = true;
      try {
        final reqs =
            await FirebaseSignaling.getJson('pairingRequests/$_inviteToken');
        if (reqs == null || !mounted) return;

        for (final entry in reqs.entries) {
          final viewerUid = entry.key;
          if (_handledRequests.contains(viewerUid)) continue;

          final rawValue = entry.value;
          if (rawValue is! Map) continue;
          final data = Map<String, dynamic>.from(rawValue);

          final status = data['status'] as String?;
          final requestedAtRaw = data['requestedAt'];
          final requestedAt =
              requestedAtRaw is num ? requestedAtRaw.toInt() : null;

          if (status == 'approval_pending' && requestedAt != null) {
            _handledRequests.add(viewerUid);
            await _showApprovalDialog(viewerUid, requestedAt);
          } else if (status == 'approved') {
            _handledRequests.add(viewerUid);
            if (mounted) {
              setState(() => _approvedViewerUid = viewerUid);
            } else {
              _approvedViewerUid = viewerUid;
            }
          } else if (status == 'rejected') {
            _handledRequests.add(viewerUid);
          }
        }
      } catch (_) {
      } finally {
        _checkingRequests = false;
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
            if (entry.value is Map) {
              final d = Map<String, dynamic>.from(entry.value as Map);
              if (d['status'] == 'approval_pending' && d['requestedAt'] is num) {
                _handledRequests.add(vUid);
                await _showApprovalDialog(
                  vUid,
                  (d['requestedAt'] as num).toInt(),
                );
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
            if (seenViewerCandidates.add(entry.key) && entry.value is Map) {
              final c = Map<String, dynamic>.from(entry.value as Map);
              await _peerConnection!.addCandidate(
                RTCIceCandidate(
                  c['candidate'] as String? ?? '',
                  c['sdpMid'] as String? ?? '',
                  (c['sdpMLineIndex'] as num?)?.toInt() ?? 0,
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
    try {
      final camStatus = await Permission.camera.request();
      await Permission.microphone.request();

      if (!camStatus.isGranted) {
        if (mounted) {
          setState(() =>
              _statusText = 'Camera permission denied. Allow in Settings.');
        }
        return;
      }

      if (cameras.isEmpty) {
        cameras = await availableCameras();
      }
      if (cameras.isEmpty) {
        if (mounted) setState(() => _statusText = 'No camera found!');
        return;
      }

      final controller = CameraController(
        cameras[0],
        ResolutionPreset.medium,
        enableAudio: true,
      );
      _controller = controller;
      await controller.initialize();

      if (!mounted) return;
      setState(() => _statusText = 'Ready to record');
      await _startContinuousLoop();
    } catch (e) {
      if (mounted) {
        setState(() => _statusText = 'Camera error: $e');
      }
    }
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
    _signalPollTimer?.cancel();
    _peerConnection?.close().catchError((_) {});
    _localStream?.dispose().catchError((_) {});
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
            icon: Icon(
              _livePublishing ? Icons.sensors : Icons.sensors_off,
              color: _livePublishing ? Colors.greenAccent : null,
            ),
            tooltip: 'Live Broadcast',
            onPressed: _toggleLiveBroadcast,
          ),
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
                  '$_statusText${_approvedViewerUid != null ? ' • Approved' : ''}',
                  style:
                      const TextStyle(color: Colors.greenAccent, fontSize: 13),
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
                      label: Text(_isRecording ? 'Stop & Save' : 'Start'),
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
   
