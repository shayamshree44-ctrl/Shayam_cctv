import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

import 'firebase_signaling.dart';

class ViewerPairScreen extends StatefulWidget {
  const ViewerPairScreen({super.key});

  @override
  State<ViewerPairScreen> createState() => _ViewerPairScreenState();
}

class _ViewerPairScreenState extends State<ViewerPairScreen> {
  final TextEditingController _tokenController = TextEditingController();

  late final MobileScannerController _scannerController;

  String _status = 'QR scan karein ya invite token paste karein';

  bool _busy = false;
  bool _approved = false;
  bool _connected = false;
  bool _scannerPaused = false;
  bool _scannerFailed = false;
  bool _connecting = false;
  bool _polling = false;
  bool _remoteDescSet = false;
  bool _rendererReady = false;
  bool _disposed = false;

  String? _activeToken;
  String? _sessionId;

  Timer? _pollTimer;

  RTCPeerConnection? _peerConnection;
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();

  final Set<String> _pushedViewerCandidates = {};
  final Set<String> _seenCameraCandidates = {};

  @override
  void initState() {
    super.initState();

    _scannerController = MobileScannerController(
      autoStart: false,
      detectionSpeed: DetectionSpeed.normal,
    );

    _initRenderer();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _startScannerSafely();
    });
  }

  bool get _isActive => mounted && !_disposed;

  Future<void> _initRenderer() async {
    try {
      await _remoteRenderer.initialize();

      if (!_isActive) return;

      setState(() {
        _rendererReady = true;
      });
    } catch (e) {
      if (!_isActive) return;

      setState(() {
        _status = 'Video renderer error: $e';
      });
    }
  }

  Future<void> _startScannerSafely() async {
    if (!_isActive || _connected || _busy) return;

    setState(() {
      _scannerPaused = true;
      _scannerFailed = false;
      _status = 'QR Scanner start ho raha hai...';
    });

    try {
      final permission = await Permission.camera.request();

      if (!_isActive) return;

      if (!permission.isGranted) {
        setState(() {
          _scannerFailed = true;
          _scannerPaused = true;
          _status = permission.isPermanentlyDenied
              ? 'Camera permission permanently denied. Settings se allow karein.'
              : 'Camera permission nahi mili. Token paste karke Pair karein.';
        });
        return;
      }

      // Purane scanner session ko safely stop karein.
      try {
        await _scannerController.stop();
      } catch (_) {}

      if (!_isActive) return;

      await Future<void>.delayed(
        const Duration(milliseconds: 350),
      );

      if (!_isActive) return;

      await _scannerController.start().timeout(
        const Duration(seconds: 12),
      );

      if (!_isActive) return;

      setState(() {
        _scannerFailed = false;
        _scannerPaused = false;
        _status = 'Camera QR code scan karein ya token paste karein';
      });
    } catch (e) {
      if (!_isActive) return;

      setState(() {
        _scannerFailed = true;
        _scannerPaused = true;
        _status = 'QR Scanner start nahi hua. Retry karein ya token paste karein.';
      });
    }
  }

  Future<void> _retryScanner() async {
    if (!_isActive || _busy) return;

    _pollTimer?.cancel();
    _pollTimer = null;

    await _resetConnection();

    if (!_isActive) return;

    setState(() {
      _activeToken = null;
      _sessionId = null;
      _approved = false;
      _connected = false;
      _scannerFailed = false;
      _scannerPaused = true;
      _status = 'Scanner dobara start ho raha hai...';
    });

    await _startScannerSafely();
  }

  Future<void> _requestPairing(String rawToken) async {
    final token = rawToken.trim().toLowerCase();

    if (!_isActive || token.isEmpty || _busy) return;

    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(token)) {
      setState(() {
        _status = 'Token 32-character hexadecimal hona chahiye';
      });
      return;
    }

    _pollTimer?.cancel();
    _pollTimer = null;

    await _resetConnection();

    if (!_isActive) return;

    setState(() {
      _busy = true;
      _activeToken = token;
      _approved = false;
      _connected = false;
      _sessionId = null;
      _scannerPaused = true;
      _scannerFailed = true;
      _status = 'Firebase Auth check ho raha hai...';
    });

    try {
      await _scannerController.stop().timeout(
        const Duration(seconds: 5),
      );
    } catch (_) {}

    if (!_isActive) return;

    await _authenticateAndSendRequest(token);
  }
    Future<void> _authenticateAndSendRequest(String token) async {
    try {
      User? user = FirebaseAuth.instance.currentUser;

      if (user == null) {
        setState(() {
          _status = 'Anonymous Firebase login ho raha hai...';
        });

        final credential = await FirebaseAuth.instance
            .signInAnonymously()
            .timeout(const Duration(seconds: 20));

        user = credential.user;
      }

      if (!_isActive) return;

      final viewerUid = user?.uid;

      if (viewerUid == null || viewerUid.isEmpty) {
        throw Exception('Firebase UID nahi mila');
      }

      setState(() {
        _status = 'Invite Firebase par check ho raha hai...';
      });

      final invite = await FirebaseSignaling.getJson(
        'pairingInvites/$token',
      ).timeout(const Duration(seconds: 15));

      if (!_isActive) return;

      if (invite == null) {
        _finishPairingError(
          'Invite nahi mila. Camera phone se naya QR/token banayein.',
        );
        return;
      }

      final expiresAt =
          (invite['expiresAt'] as num?)?.toInt() ?? 0;

      if (expiresAt <= 0 ||
          DateTime.now().millisecondsSinceEpoch > expiresAt) {
        _finishPairingError('Invite expire ho gaya. Naya token banayein.');
        return;
      }

      setState(() {
        _status = 'Camera phone ko pairing request bhej rahe hain...';
      });

      final now = DateTime.now().millisecondsSinceEpoch;

      final ok = await FirebaseSignaling.putJson(
        'pairingRequests/$token/$viewerUid',
        {
          'viewerUid': viewerUid,
          'status': 'approval_pending',
          'requestedAt': now,
        },
      ).timeout(const Duration(seconds: 15));

      if (!_isActive) return;

      if (!ok) {
        _finishPairingError(
          'Firebase request fail. Database rules aur connection check karein.',
        );
        return;
      }

      setState(() {
        _busy = false;
        _scannerPaused = true;
        _scannerFailed = true;
        _status = 'Request bhej di. Camera phone par Approve karein...';
      });

      _startApprovalPolling(token, viewerUid);
    } on TimeoutException {
      _finishPairingError(
        'Firebase response timeout. Internet check karke dobara Pair karein.',
      );
    } on FirebaseAuthException catch (e) {
      _finishPairingError(
        'Firebase Auth error (${e.code}): ${e.message ?? 'Login fail'}',
      );
    } catch (e) {
      _finishPairingError('Pairing error: $e');
    }
  }

  void _finishPairingError(String message) {
    if (!_isActive) return;

    _pollTimer?.cancel();
    _pollTimer = null;

    setState(() {
      _busy = false;
      _approved = false;
      _connected = false;
      _scannerPaused = true;
      _scannerFailed = true;
      _status = message;
    });
  }

  void _startApprovalPolling(String token, String viewerUid) {
    _pollTimer?.cancel();

    _pollTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _checkApproval(token, viewerUid),
    );
  }

  Future<void> _checkApproval(
    String token,
    String viewerUid,
  ) async {
    if (!_isActive ||
        _activeToken != token ||
        _polling) {
      return;
    }

    _polling = true;

    try {
      final reqData = await FirebaseSignaling.getJson(
        'pairingRequests/$token/$viewerUid',
      ).timeout(const Duration(seconds: 12));

      if (!_isActive || _activeToken != token) return;

      final status = reqData?['status'] as String?;

      if (status == 'rejected') {
        _pollTimer?.cancel();
        _pollTimer = null;

        setState(() {
          _approved = false;
          _status = 'Camera phone ne pairing reject kar di.';
        });
        return;
      }

      if (status == 'approved' && !_approved) {
        setState(() {
          _approved = true;
          _status = 'Approved! Camera ka LIVE session wait ho raha hai...';
        });
      }

      if (_approved && !_connected) {
        await _connectWebRtc(token, viewerUid);
      }
    } on TimeoutException {
      if (_isActive && _activeToken == token) {
        setState(() {
          _status = 'Firebase slow hai. Approval check dobara hoga...';
        });
      }
    } catch (e) {
      if (_isActive && _activeToken == token) {
        setState(() {
          _status = 'Approval check error: $e';
        });
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _resetConnection() async {
    final oldPc = _peerConnection;
    _peerConnection = null;

    try {
      await oldPc?.close();
    } catch (_) {}

    try {
      _remoteRenderer.srcObject = null;
    } catch (_) {}

    _pushedViewerCandidates.clear();
    _seenCameraCandidates.clear();

    _remoteDescSet = false;
    _connecting = false;
  }
    Future<void> _connectWebRtc(
    String token,
    String viewerUid,
  ) async {
    if (_connecting || !_isActive) return;

    _connecting = true;

    try {
      final currentSessionRaw =
          await FirebaseSignaling.getRawJson(
        'webrtcSessions/$token/currentSessionId',
      ).timeout(const Duration(seconds: 12));

      if (!_isActive) return;

      final sessionId =
          currentSessionRaw is String ? currentSessionRaw : null;

      if (sessionId == null || sessionId.isEmpty) {
        setState(() {
          _status = 'Approved. Camera phone par LIVE icon dabayein...';
        });
        return;
      }

      if (_sessionId != sessionId) {
        await _resetConnection();

        if (!_isActive) return;

        _sessionId = sessionId;
      }

      final sessionPath =
          'webrtcSessions/$token/sessions/$sessionId';

      final offerMap = await FirebaseSignaling.getJson(
        '$sessionPath/offer',
      ).timeout(const Duration(seconds: 12));

      if (!_isActive) return;

      if (offerMap == null || offerMap['sdp'] == null) {
        setState(() {
          _status = 'Camera ka WebRTC offer wait ho raha hai...';
        });
        return;
      }

      if (_peerConnection == null) {
        final pc = await createPeerConnection(kFreeRtcConfig);

        if (!_isActive) {
          await pc.close();
          return;
        }

        _peerConnection = pc;

        pc.onTrack = (RTCTrackEvent event) {
          if (!_isActive || event.streams.isEmpty) return;

          _remoteRenderer.srcObject = event.streams.first;

          setState(() {
            _connected = true;
            _status = 'LIVE Connected';
          });
        };

        pc.onIceCandidate = (RTCIceCandidate candidate) async {
          if (!_isActive || candidate.candidate == null) return;

          final sdpMid = candidate.sdpMid ?? '';
          final sdpMLineIndex = candidate.sdpMLineIndex ?? 0;

          final key =
              '$sdpMid:$sdpMLineIndex:${candidate.candidate}';

          if (!_pushedViewerCandidates.add(key)) return;

          try {
            await FirebaseSignaling.postJson(
              '$sessionPath/viewerCandidates',
              {
                'sdpMid': sdpMid,
                'sdpMLineIndex': sdpMLineIndex,
                'candidate': candidate.candidate,
                'senderUid': viewerUid,
              },
            ).timeout(const Duration(seconds: 12));
          } catch (_) {
            _pushedViewerCandidates.remove(key);
          }
        };
      }

      final pc = _peerConnection;
      if (pc == null) return;

      if (!_remoteDescSet) {
        await pc.setRemoteDescription(
          RTCSessionDescription(
            offerMap['sdp'] as String,
            offerMap['type'] as String? ?? 'offer',
          ),
        );

        if (!_isActive) return;

        _remoteDescSet = true;

        final answer = await pc.createAnswer();

        await pc.setLocalDescription(answer);

        if (!_isActive) return;

        final answerOk = await FirebaseSignaling.putJson(
          '$sessionPath/answer',
          {
            'type': 'answer',
            'sdp': answer.sdp,
            'senderUid': viewerUid,
            'createdAt': DateTime.now().millisecondsSinceEpoch,
          },
        ).timeout(const Duration(seconds: 15));

        if (!answerOk) {
          throw Exception('WebRTC answer Firebase par save nahi hua');
        }

        if (_isActive) {
          setState(() {
            _status = 'Answer bhej diya. LIVE connection wait ho raha hai...';
          });
        }
      }

      await _readCameraCandidates(sessionPath);
    } on TimeoutException {
      if (_isActive) {
        setState(() {
          _status = 'WebRTC Firebase timeout. Dobara connection try hoga...';
        });
      }
    } catch (e) {
      if (_isActive) {
        setState(() {
          _status = 'WebRTC error: $e';
        });
      }
    } finally {
      _connecting = false;
    }
  }

  Future<void> _readCameraCandidates(String sessionPath) async {
    final pc = _peerConnection;
    if (pc == null || !_isActive) return;

    final camCandidates = await FirebaseSignaling.getJson(
      '$sessionPath/cameraCandidates',
    ).timeout(const Duration(seconds: 12));

    if (!_isActive || _peerConnection == null || camCandidates == null) {
      return;
    }

    for (final entry in camCandidates.entries) {
      if (!_isActive || _peerConnection == null) return;

      if (_seenCameraCandidates.contains(entry.key)) continue;
      if (entry.value is! Map) continue;

      final candidateData =
          Map<String, dynamic>.from(entry.value as Map);

      final candidateString =
          candidateData['candidate'] as String?;

      if (candidateString == null || candidateString.isEmpty) {
        continue;
      }

      try {
        await _peerConnection!.addCandidate(
          RTCIceCandidate(
            candidateString,
            candidateData['sdpMid'] as String? ?? '',
            (candidateData['sdpMLineIndex'] as num?)?.toInt() ?? 0,
          ),
        );

        _seenCameraCandidates.add(entry.key);
      } catch (_) {
        // Agle polling cycle mein candidate dobara try hoga.
      }
    }
  }

  void _onBarcodeDetect(BarcodeCapture capture) {
    if (!_isActive || _scannerPaused || _busy || _connected) {
      return;
    }

    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;

      if (value == null || value.trim().isEmpty) continue;

      final token = value.trim();

      if (!RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(token)) {
        setState(() {
          _status = 'QR mein valid 32-character pairing token nahi hai.';
        });
        continue;
      }

      _scannerPaused = true;
      _tokenController.text = token;

      _requestPairing(token);
      break;
    }
  }
    void _markScannerFailed(String errorCode) {
    if (!_isActive || _scannerFailed) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isActive || _scannerFailed) return;

      setState(() {
        _scannerFailed = true;
        _scannerPaused = true;
        _status =
            'QR Scanner error ($errorCode). Retry karein ya token paste karein.';
      });

      _scannerController.stop().catchError((_) {});
    });
  }

  @override
  void dispose() {
    _disposed = true;

    _pollTimer?.cancel();
    _pollTimer = null;

    _scannerController.dispose();
    _tokenController.dispose();

    final pc = _peerConnection;
    _peerConnection = null;

    pc?.close().catchError((_) {});

    try {
      _remoteRenderer.srcObject = null;
    } catch (_) {}

    _remoteRenderer.dispose();

    super.dispose();
  }

  Widget _buildScannerArea() {
    if (_connected && _rendererReady) {
      return RTCVideoView(
        _remoteRenderer,
        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
      );
    }

    if (!_rendererReady && _connected == false) {
      // Scanner ko renderer initialization ke liye block nahi karna.
    }

    if (_scannerFailed || _scannerPaused) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _connected ? Icons.videocam : Icons.qr_code_scanner,
                color: Colors.amber,
                size: 42,
              ),
              const SizedBox(height: 14),
              Text(
                _status,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.amber,
                  fontSize: 16,
                ),
              ),
              if (_activeToken != null) ...[
                const SizedBox(height: 10),
                Text(
                  'Session: ${_sessionId ?? 'waiting'}',
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 18),
              if (!_connected)
                ElevatedButton.icon(
                  onPressed: _busy ? null : _retryScanner,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry Scanner'),
                ),
            ],
          ),
        ),
      );
    }

    return MobileScanner(
      controller: _scannerController,
      onDetect: _onBarcodeDetect,
      errorBuilder: (context, error, child) {
        _markScannerFailed(error.errorCode.name);

        return Center(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.camera_alt_outlined,
                  color: Colors.amber,
                  size: 40,
                ),
                const SizedBox(height: 12),
                Text(
                  'QR Scanner error (${error.errorCode.name})\n'
                  'Neeche token paste karke Pair dabayein.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.amber,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  onPressed: _busy ? null : _retryScanner,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry Scanner'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Live Pair'),
      ),
      body: Column(
        children: [
          Expanded(
            flex: 3,
            child: _buildScannerArea(),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 18),
            color: Colors.black87,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _status,
                  style: const TextStyle(
                    color: Colors.amber,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _tokenController,
                        enabled: !_busy,
                        textCapitalization: TextCapitalization.none,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: const InputDecoration(
                          hintText: 'Paste 32-character invite token',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: _busy
                          ? null
                          : () {
                              _requestPairing(_tokenController.text);
                            },
                      child: Text(_busy ? 'Wait...' : 'Pair'),
                    ),
                  ],
                ),
                if (_busy) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
