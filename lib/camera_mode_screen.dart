import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:path_provider/path_provider.dart';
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
  bool _cameraStarting = false;
  bool _cameraReleasedForLive = false;
  MediaRecorder? _liveMediaRecorder;
  String? _liveRecordingPath;
  Timer? _liveRecordingTimer;
  bool _liveRecordingBusy = false;

  late final String _inviteToken;
  String _sessionId = '';

  String? _approvedViewerUid;

  final Set<String> _handledRequests = {};
  final Set<String> _pushedCameraCandidates = {};

  Timer? _loopTimer;
  Timer? _motionIdleTimer;
  Timer? _signalPollTimer;

  Uint8List? _previousSample;

  DateTime _lastFrameCheck = DateTime.fromMillisecondsSinceEpoch(0);

  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;

  String _statusText = 'Starting camera...';
  String _lastSavedPath = '';

  @override
  void initState() {
    super.initState();

    _inviteToken = _generateHexToken32();
    WakelockPlus.enable();

    _initCamera();
    _initInvite();
  }

  String _generateHexToken32() {
    final rnd = Random.secure();
    final buf = StringBuffer();

    for (int i = 0; i < 32; i++) {
      buf.write(rnd.nextInt(16).toRadixString(16));
    }

    return buf.toString();
  }

  Future<void> _requestMediaPermissions() async {
    if (!Platform.isAndroid) return;

    try {
      final storageStatus = await Permission.storage.status;
      if (!storageStatus.isGranted) {
        await Permission.storage.request();
      }
    } catch (_) {}
  }

  Future<void> _initInvite() async {
    User? user = FirebaseAuth.instance.currentUser;

    if (user == null) {
      try {
        final credential =
            await FirebaseAuth.instance.signInAnonymously();
        user = credential.user;
      } catch (_) {
        if (mounted) {
          setState(() {
            _statusText = 'Camera ready. Firebase login failed.';
          });
        }
        return;
      }
    }

    final uid = user?.uid;
    if (uid == null) {
      if (mounted) {
        setState(() {
          _statusText = 'Camera ready. Authentication unavailable.';
        });
      }
      return;
    }

    final expiresAt =
        DateTime.now().millisecondsSinceEpoch + (24 * 60 * 60 * 1000);

    final ok = await FirebaseSignaling.putJson(
      'pairingInvites/$_inviteToken',
      {
        'cameraUid': uid,
        'expiresAt': expiresAt,
        'status': 'waiting',
      },
    );

    if (!mounted) return;

    if (ok) {
      _startRequestWatcher();
      if (_controller?.value.isInitialized == true) {
        setState(() {
          _statusText = 'Camera ready. QR pairing available.';
        });
      }
    } else {
      setState(() {
        _statusText = 'Camera ready. Invite publish failed - check Firebase.';
      });
    }
  }
  void _startRequestWatcher() {
    _signalPollTimer?.cancel();

    _signalPollTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) async {
        if (_checkingRequests || !mounted || _livePublishing) return;
        if (FirebaseAuth.instance.currentUser == null) return;

        _checkingRequests = true;

        try {
          final requests = await FirebaseSignaling.getJson(
            'pairingRequests/$_inviteToken',
          );

          if (requests == null || !mounted) return;

          for (final entry in requests.entries) {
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
                setState(() {
                  _approvedViewerUid = viewerUid;
                  _statusText = 'Viewer approved. Tap Live icon.';
                });
              }
            } else if (status == 'rejected') {
              _handledRequests.add(viewerUid);
            }
          }
        } catch (_) {
        } finally {
          _checkingRequests = false;
        }
      },
    );
  }

  Future<void> _showApprovalDialog(
    String viewerUid,
    int requestedAt,
  ) async {
    if (!mounted) return;

    final approved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Viewer Pair Request'),
          content: Text('Allow viewer ($viewerUid) to watch live?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Reject'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Approve'),
            ),
          ],
        );
      },
    );

    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    final decision = approved == true ? 'approved' : 'rejected';

    await FirebaseSignaling.putJson(
      'pairingRequests/$_inviteToken/$viewerUid',
      {
        'viewerUid': viewerUid,
        'status': decision,
        'requestedAt': requestedAt,
        'reviewedAt': DateTime.now().millisecondsSinceEpoch,
      },
    );

    if (approved == true) {
      _approvedViewerUid = viewerUid;
      if (mounted) {
        setState(() {
          _statusText = 'Viewer approved. Tap Live icon.';
        });
      }
    }
  }

  void _showQrDialog() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Shop Camera QR'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 226,
                height: 226,
                color: Colors.white,
                padding: const EdgeInsets.all(10),
                child: QrImageView(
                  data: _inviteToken,
                  version: QrVersions.auto,
                  size: 206,
                  backgroundColor: Colors.white,
                  errorCorrectionLevel: QrErrorCorrectLevel.M,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Pairing token',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 5),
              SelectableText(
                _inviteToken,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 8),
              const Text(
                'Token is valid only while the invite exists.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }
  Future<void> _toggleLiveBroadcast() async {
    if (_livePublishing) {
      await _stopLiveBroadcast();
      return;
    }

    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      if (mounted) {
        setState(() => _statusText = 'Firebase authentication not ready.');
      }
      return;
    }

    if (_approvedViewerUid == null) {
      if (mounted) {
        setState(
          () => _statusText = 'Approve a viewer before starting LIVE.',
        );
      }
      return;
    }

    try {
      setState(() {
        _livePublishing = true;
        _statusText = 'Preparing camera for LIVE...';
      });

      final now = DateTime.now().millisecondsSinceEpoch;
      _sessionId = 'sess_${now}_${Random.secure().nextInt(999999)}';

      await _prepareCameraForLive();
      if (!mounted) return;

      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (!mounted) return;

      setState(() => _statusText = 'Starting WebRTC camera...');

      // Do not let a denied microphone permission block video-only LIVE.
      final microphoneAllowed =
          await Permission.microphone.isGranted;

      _localStream = await navigator.mediaDevices.getUserMedia({
        'audio': microphoneAllowed,
        'video': {
          'facingMode': 'environment',
          'width': {'ideal': 640},
          'height': {'ideal': 480},
          'frameRate': {'ideal': 20},
        },
      });

      // Record the very same WebRTC camera track used for LIVE. This avoids
      // opening the physical camera a second time and keeps recording active.
      await _startLiveRecordingSegment();

      final sessionPath = 'webrtcSessions/$_inviteToken/sessions/$_sessionId';

      final sessionSaved = await FirebaseSignaling.putJson(
        sessionPath,
        {
          'sessionId': _sessionId,
          'createdAt': now,
          'cameraUid': uid,
          'viewerUid': _approvedViewerUid,
        },
      );

      if (!sessionSaved) {
        throw Exception('Could not create WebRTC session in Firebase.');
      }

      final currentSessionPublished = await FirebaseSignaling.putJson(
        'webrtcSessions/$_inviteToken/currentSessionId',
        _sessionId,
      );

      if (!currentSessionPublished) {
        throw Exception('Could not publish current LIVE session to Firebase.');
      }

      _peerConnection = await createPeerConnection(kFreeRtcConfig);

      for (final track in _localStream!.getTracks()) {
        await _peerConnection!.addTrack(track, _localStream!);
      }

      _pushedCameraCandidates.clear();

      _peerConnection!.onIceCandidate = (RTCIceCandidate candidate) async {
        if (candidate.candidate == null) return;

        final sdpMid = candidate.sdpMid ?? '';
        final sdpMLineIndex = candidate.sdpMLineIndex ?? 0;
        final key = '$sdpMid:$sdpMLineIndex:${candidate.candidate}';

        if (_pushedCameraCandidates.add(key)) {
          final pushed = await FirebaseSignaling.postJson(
            '$sessionPath/cameraCandidates',
            {
              'sdpMid': sdpMid,
              'sdpMLineIndex': sdpMLineIndex,
              'candidate': candidate.candidate,
              'senderUid': uid,
            },
          );

          // postJson returns null on an HTTP/Firebase failure; allow the
          // candidate to be retried instead of marking it as delivered.
          if (pushed == null) {
            _pushedCameraCandidates.remove(key);
          }
        }
      };

      final offer = await _peerConnection!.createOffer();
      await _peerConnection!.setLocalDescription(offer);

      final offerSaved = await FirebaseSignaling.putJson(
        '$sessionPath/offer',
        {
          'type': 'offer',
          'sdp': offer.sdp,
          'senderUid': uid,
          'createdAt': DateTime.now().millisecondsSinceEpoch,
        },
      );

      if (!offerSaved) {
        throw Exception('Could not publish WebRTC offer.');
      }

      if (!mounted) return;
      setState(() => _statusText = 'LIVE started. Waiting for viewer...');

      final livePeerConnection = _peerConnection!;
      final Set<String> seenViewerCandidates = {};
      bool answerApplied = false;
      bool polling = false;

      _signalPollTimer?.cancel();

      _signalPollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) async {
          if (!_livePublishing ||
              !mounted ||
              !identical(livePeerConnection, _peerConnection) ||
              _sessionId.isEmpty ||
              polling) {
            return;
          }
          polling = true;

          try {
            if (!answerApplied) {
              final answerMap = await FirebaseSignaling.getJson(
                '$sessionPath/answer',
              );

              // Ignore a response from an old session after LIVE is restarted.
              if (!_livePublishing ||
                  !mounted ||
                  !identical(livePeerConnection, _peerConnection) ||
                  _sessionId != sessionPath.split('/').last) {
                return;
              }

              if (answerMap != null && answerMap['sdp'] is String) {
                await livePeerConnection.setRemoteDescription(
                  RTCSessionDescription(
                    answerMap['sdp'] as String,
                    answerMap['type'] as String? ?? 'answer',
                  ),
                );
                answerApplied = true;
                if (mounted &&
                    _livePublishing &&
                    identical(livePeerConnection, _peerConnection)) {
                  setState(() => _statusText = 'Viewer connected (LIVE).');
                }
              }
            }

            final candidates = await FirebaseSignaling.getJson(
              '$sessionPath/viewerCandidates',
            );

            if (!_livePublishing ||
                !mounted ||
                !identical(livePeerConnection, _peerConnection) ||
                _sessionId != sessionPath.split('/').last ||
                candidates == null) {
              return;
            }

            for (final entry in candidates.entries) {
              if (!_livePublishing ||
                  !mounted ||
                  !identical(livePeerConnection, _peerConnection) ||
                  _sessionId != sessionPath.split('/').last) {
                return;
              }
              if (seenViewerCandidates.contains(entry.key)) continue;
              if (entry.value is! Map) continue;

              final candidateData =
                  Map<String, dynamic>.from(entry.value as Map);
              final candidateText = candidateData['candidate'] as String?;
              if (candidateText == null || candidateText.isEmpty) continue;

              await livePeerConnection.addCandidate(
                RTCIceCandidate(
                  candidateText,
                  candidateData['sdpMid'] as String?,
                  (candidateData['sdpMLineIndex'] as num?)?.toInt() ?? 0,
                ),
              );
              seenViewerCandidates.add(entry.key);
            }
          } catch (_) {
          } finally {
            polling = false;
          }
        },
      );
    } catch (e) {
      await _stopLiveBroadcast();
      if (mounted) {
        setState(() => _statusText = 'LIVE error: $e');
      }
    }
  }

  Future<void> _startLiveRecordingSegment() async {
    if (!_livePublishing ||
        _localStream == null ||
        _liveMediaRecorder != null ||
        _liveRecordingBusy) {
      return;
    }

    _liveRecordingBusy = true;
    try {
      final videoTracks = _localStream!.getVideoTracks();
      if (videoTracks.isEmpty) {
        throw Exception('LIVE video track is unavailable.');
      }

      // App-specific external storage is writable without broad public
      // storage access and is included in the playback directory scan.
      final baseDirectory = await getExternalStorageDirectory() ??
          await getTemporaryDirectory();
      if (!await baseDirectory.exists()) {
        await baseDirectory.create(recursive: true);
      }

      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .replaceAll('.', '-');
      final path = '${baseDirectory.path}/ShyamCCTV_LIVE_$stamp.mp4';
      final audioTracks = _localStream!.getAudioTracks();
      final recorder = MediaRecorder(albumName: 'ShyamCCTV');

      await recorder.start(
        path,
        videoTrack: videoTracks.first,
        audioChannel: audioTracks.isNotEmpty
            ? RecorderAudioChannel.INPUT
            : null,
      );

      _liveMediaRecorder = recorder;
      _liveRecordingPath = path;

      if (mounted) {
        setState(() {
          _isRecording = true;
          _lastSavedPath = path;
          _statusText = 'LIVE + local recording active...';
        });
      }

      _liveRecordingTimer ??= Timer.periodic(
        const Duration(minutes: 5),
        (_) async {
          if (!_livePublishing || _liveRecordingBusy) return;
          await _finishLiveRecordingSegment();
          if (_livePublishing) {
            await _startLiveRecordingSegment();
          }
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _isRecording = false;
          _statusText = 'LIVE active, but LIVE recording failed: $e';
        });
      }
    } finally {
      _liveRecordingBusy = false;
    }
  }

  Future<void> _finishLiveRecordingSegment() async {
    final recorder = _liveMediaRecorder;
    final path = _liveRecordingPath;
    if (recorder == null || _liveRecordingBusy) return;

    _liveRecordingBusy = true;
    _liveMediaRecorder = null;
    _liveRecordingPath = null;

    try {
      await recorder.stop();
      if (path != null) {
        final file = File(path);
        if (await file.exists() && await file.length() > 0) {
          if (mounted) {
            setState(() {
              _lastSavedPath = path;
              _isRecording = false;
              _statusText = _livePublishing
                  ? 'LIVE active. Recording segment saved.'
                  : 'LIVE recording saved.';
            });
          }
        } else if (mounted) {
          setState(() {
            _isRecording = false;
            _statusText = 'LIVE recording file was not created.';
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isRecording = false;
          _statusText = 'Could not finish LIVE recording: $e';
        });
      }
    } finally {
      _liveRecordingBusy = false;
    }
  }

  Future<void> _prepareCameraForLive() async {
    _loopTimer?.cancel();
    _motionIdleTimer?.cancel();

    await _stopMotionDetectionStream();

    final controller = _controller;
    if (controller != null) {
      try {
        if (controller.value.isRecordingVideo) {
          await _saveCurrentClip(restartAfter: false);
        }
      } catch (_) {}

      try {
        await controller.dispose();
      } catch (_) {}

      _controller = null;
    }

    _cameraReleasedForLive = true;

    if (mounted) {
      setState(() {
        _isRecording = false;
        _statusText = 'Camera released. Starting LIVE...';
      });
    }
  }

  Future<void> _stopLiveBroadcast() async {
    _liveRecordingTimer?.cancel();
    _liveRecordingTimer = null;
    // If a segment is currently starting/stopping, let that operation finish
    // before closing the camera stream underneath MediaRecorder.
    while (_liveRecordingBusy) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await _finishLiveRecordingSegment();

    _signalPollTimer?.cancel();
    _signalPollTimer = null;

    _pushedCameraCandidates.clear();

    try {
      await _peerConnection?.close();
    } catch (_) {}
    _peerConnection = null;

    try {
      if (_localStream != null) {
        for (final track in _localStream!.getTracks()) {
          try {
            await track.stop();
          } catch (_) {}
        }
        await _localStream!.dispose();
      }
    } catch (_) {}
    _localStream = null;

    if (!mounted) return;

    setState(() {
      _livePublishing = false;
      _statusText = 'LIVE stopped. Restarting camera...';
    });

    if (_cameraReleasedForLive) {
      _cameraReleasedForLive = false;
      await _initCamera();
    } else {
      _startRequestWatcher();
    }
  }
  Future<void> _initCamera() async {
    if (_cameraStarting) return;
    _cameraStarting = true;

    try {
      final cameraStatus = await Permission.camera.request();
      if (!cameraStatus.isGranted) {
        if (mounted) {
          setState(() {
            _statusText = 'Camera permission denied. Allow it in Settings.';
          });
        }
        return;
      }

      final microphoneStatus = await Permission.microphone.request();
      await _requestMediaPermissions();

      if (cameras.isEmpty) {
        cameras = await availableCameras();
      }

      if (cameras.isEmpty) {
        if (mounted) {
          setState(() => _statusText = 'No camera found on this phone.');
        }
        return;
      }

      CameraDescription selectedCamera = cameras.first;
      for (final camera in cameras) {
        if (camera.lensDirection == CameraLensDirection.back) {
          selectedCamera = camera;
          break;
        }
      }

      final controller = CameraController(
        selectedCamera,
        ResolutionPreset.medium,
        enableAudio: microphoneStatus.isGranted,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );

      _controller = controller;
      await controller.initialize();

      if (!mounted) return;
      setState(() => _statusText = 'Camera ready.');

      if (_motionSensorOn) {
        await _startMotionDetectionStream();
      } else {
        await _startContinuousLoop();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _statusText = 'Camera error: $e');
      }
    } finally {
      _cameraStarting = false;
    }
  }

  Future<void> _startContinuousLoop() async {
    final controller = _controller;
    if (controller == null ||
        !controller.value.isInitialized ||
        _livePublishing ||
        _isBusyWithClip) {
      return;
    }

    if (_isStreamingFrames) {
      await _stopMotionDetectionStream();
    }

    try {
      if (!controller.value.isRecordingVideo) {
        await controller.startVideoRecording();
      }

      if (!mounted) return;
      setState(() {
        _isRecording = true;
        _statusText = 'Continuous recording active...';
      });

      _loopTimer?.cancel();
      _loopTimer = Timer.periodic(
        const Duration(minutes: 5),
        (_) async {
          if (_isRecording && !_motionSensorOn && !_livePublishing) {
            await _saveCurrentClip(restartAfter: true);
          }
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _isRecording = false;
          _statusText = 'Recording start error: $e';
        });
      }
    }
  }

  Future<void> _toggleMotionSensor(bool enabled) async {
    if (_livePublishing) return;

    if (mounted) {
      setState(() {
        _motionSensorOn = enabled;
        _previousSample = null;
      });
    }

    if (enabled) {
      await _startMotionDetectionStream();
    } else {
      await _stopMotionDetectionStream();
      _motionIdleTimer?.cancel();
      await _startContinuousLoop();
    }
  }

  Future<void> _startMotionDetectionStream() async {
    final controller = _controller;
    if (controller == null ||
        !controller.value.isInitialized ||
        _livePublishing ||
        _isStreamingFrames) {
      return;
    }

    _loopTimer?.cancel();

    try {
      if (controller.value.isRecordingVideo) {
        await _saveCurrentClip(restartAfter: false);
      }

      if (!mounted) return;
      _isStreamingFrames = true;

      setState(() {
        _isRecording = false;
        _statusText = 'Motion sensor active - waiting...';
      });

      await controller.startImageStream(
        (CameraImage image) async {
          if (!_motionSensorOn || _isBusyWithClip || _livePublishing) return;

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
        },
      );
    } catch (e) {
      _isStreamingFrames = false;
      if (mounted) {
        setState(() => _statusText = 'Motion sensor error: $e');
      }
      await _startContinuousLoop();
    }
  }

  Future<void> _stopMotionDetectionStream() async {
    final controller = _controller;
    if (!_isStreamingFrames || controller == null) return;

    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (_) {}

    _isStreamingFrames = false;
  }

  Uint8List _buildFrameSample(CameraImage image) {
    if (image.planes.isEmpty) return Uint8List(0);
    final bytes = image.planes.first.bytes;
    if (bytes.isEmpty) return Uint8List(0);

    final step = (bytes.length ~/ 400).clamp(1, 500);
    final sampled = <int>[];

    for (int i = 0; i < bytes.length && sampled.length < 400; i += step) {
      sampled.add(bytes[i]);
    }

    return Uint8List.fromList(sampled);
  }

  double _calculateDiff(Uint8List a, Uint8List b) {
    final length = a.length < b.length ? a.length : b.length;
    if (length == 0) return 0;

    double sum = 0;
    for (int i = 0; i < length; i++) {
      sum += (a[i] - b[i]).abs();
    }

    return sum / length;
  }

  Future<void> _onMotionDetected() async {
    if (!_motionSensorOn ||
        _livePublishing ||
        _isBusyWithClip ||
        _controller == null) {
      return;
    }

    _motionIdleTimer?.cancel();
    _motionIdleTimer = Timer(
      const Duration(seconds: 15),
      () async {
        if (!_motionSensorOn || !_isRecording || _isBusyWithClip || !mounted) {
          return;
        }

        await _saveCurrentClip(restartAfter: false);
        if (!mounted) return;

        // Let CameraX finalize the video session before image streaming resumes.
        await Future<void>.delayed(const Duration(milliseconds: 350));

        setState(() {
          _isRecording = false;
          _statusText = 'Motion stopped. Clip saved. Waiting...';
        });

        if (_motionSensorOn && !_livePublishing) {
          await _startMotionDetectionStream();
        }
      },
    );

    if (_isRecording) return;

    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;

    _isBusyWithClip = true;
    try {
      if (_isStreamingFrames) {
        await _stopMotionDetectionStream();
        // CameraX needs a short hand-off period after image streaming ends
        // before it can safely switch this camera to video recording.
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
      if (!controller.value.isRecordingVideo) {
        await controller.startVideoRecording();
      }
      if (mounted) {
        setState(() {
          _isRecording = true;
          _statusText = 'Motion detected! Recording...';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _statusText = 'Motion recording error: $e');
      }
    } finally {
      _isBusyWithClip = false;
    }
  }

  Future<void> _saveCurrentClip({required bool restartAfter}) async {
    final controller = _controller;
    if (controller == null ||
        !controller.value.isInitialized ||
        !controller.value.isRecordingVideo ||
        _isBusyWithClip) {
      return;
    }

    _isBusyWithClip = true;

    try {
      final XFile tempFile = await controller.stopVideoRecording();
      final srcFile = File(tempFile.path);

      if (!await srcFile.exists() || await srcFile.length() == 0) {
        throw Exception('Recorded video file is empty.');
      }

      final saveDirectory = await getShyamSaveDirectory();
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')[0];
      final fileName = 'ShyamCCTV_$stamp.mp4';
      final targetFile = File('${saveDirectory.path}/$fileName');

      try {
        await srcFile.copy(targetFile.path);
        try {
          await srcFile.delete();
        } catch (_) {}
      } catch (copyErr) {
        if (!mounted) return;
        setState(() {
          _lastSavedPath = srcFile.path;
          _statusText = 'Saved locally (Movies blocked): $copyErr';
        });
        return;
      }

      if (!mounted) return;
      setState(() {
        _lastSavedPath = targetFile.path;
        _statusText = 'Saved: Movies/ShyamCCTV_Recordings/$fileName';
      });

      if (restartAfter &&
          _isRecording &&
          !_livePublishing &&
          !controller.value.isRecordingVideo) {
        await controller.startVideoRecording();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _statusText = 'Clip save error: $e');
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
      _previousSample = null;
      if (_lastSavedPath.isNotEmpty) {
        _statusText = 'Recording stopped and saved.';
      }
    });
  }
  Future<void> _disposeLiveResources() async {
    // Finish the MP4 before stopping the WebRTC tracks it is recording.
    final recorder = _liveMediaRecorder;
    final peerConnection = _peerConnection;
    final stream = _localStream;

    _liveMediaRecorder = null;
    _liveRecordingPath = null;
    _peerConnection = null;
    _localStream = null;

    try {
      await recorder?.stop();
    } catch (_) {}

    try {
      await peerConnection?.close();
    } catch (_) {}

    if (stream != null) {
      try {
        for (final track in stream.getTracks()) {
          track.stop();
        }
        await stream.dispose();
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _loopTimer?.cancel();
    _motionIdleTimer?.cancel();
    _signalPollTimer?.cancel();
    _liveRecordingTimer?.cancel();
    _liveRecordingTimer = null;

    // Do not stop camera tracks until MediaRecorder has finalized its file.
    unawaited(_disposeLiveResources());

    final controller = _controller;
    if (controller != null) {
      if (_isStreamingFrames) {
        controller.stopImageStream().catchError((_) {});
      }
      controller.dispose();
    }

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
              style: TextStyle(color: Colors.white24, fontSize: 15),
            ),
          ),
        ),
      );
    }

    final cameraReady =
        _controller != null && _controller!.value.isInitialized;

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
            onChanged: _livePublishing ? null : _toggleMotionSensor,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _livePublishing
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.sensors,
                            size: 52,
                            color: Colors.greenAccent,
                          ),
                          SizedBox(height: 12),
                          Text(
                            'LIVE WebRTC Broadcasting...',
                            style: TextStyle(
                              color: Colors.greenAccent,
                              fontSize: 16,
                            ),
                          ),
                          SizedBox(height: 6),
                          Text(
                            'LIVE and recording use the same camera stream.',
                            style: TextStyle(color: Colors.white70),
                          ),
                        ],
                      ),
                    ),
                  )
                : cameraReady
                    ? CameraPreview(_controller!)
                    : Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.camera_alt, size: 48),
                              const SizedBox(height: 12),
                              Text(_statusText, textAlign: TextAlign.center),
                              const SizedBox(height: 12),
                              ElevatedButton.icon(
                                onPressed:
                                    _cameraStarting ? null : _initCamera,
                                icon: const Icon(Icons.refresh),
                                label: const Text('Retry Camera'),
                              ),
                            ],
                          ),
                        ),
                      ),
          ),
          Container(
            padding: const EdgeInsets.all(14),
            color: Colors.black87,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '$_statusText${_approvedViewerUid != null ? ' • Approved' : ''}',
                  style: const TextStyle(
                    color: Colors.greenAccent,
                    fontSize: 13,
                  ),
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
                      onPressed: _livePublishing
                          ? (_localStream == null
                              ? null
                              : _isRecording
                                  ? () async {
                                      _liveRecordingTimer?.cancel();
                                      _liveRecordingTimer = null;
                                      await _finishLiveRecordingSegment();
                                    }
                                  : _startLiveRecordingSegment)
                          : !cameraReady
                              ? null
                              : _isRecording
                                  ? _stopAndSave
                                  : _motionSensorOn
                                      ? _startMotionDetectionStream
                                      : _startContinuousLoop,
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
