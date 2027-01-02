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

class _ViewerPairScreenState extends State<ViewerPairScreen>
    with WidgetsBindingObserver {
  final TextEditingController _tokenController = TextEditingController();
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();

  MobileScannerController? _scannerController;

  String _status = 'QR scan karein ya 32-character token paste karein';
  String? _activeToken;
  String? _sessionId;

  bool _scannerReady = false;
  bool _scannerStarting = false;
  bool _scannerFailed = false;
  bool _scannerPaused = false;
  bool _busy = false;
  bool _approved = false;
  bool _connected = false;
  bool _connecting = false;
  bool _remoteDescSet = false;
  bool _rendererReady = false;
  bool _rendererInitialized = false;
  bool _rendererDisposeStarted = false;
  bool _polling = false;
  bool _disposed = false;

  Future<void>? _rendererInitFuture;

  Timer? _pollTimer;
  Timer? _candidateTimer;

  RTCPeerConnection? _peerConnection;

  final Set<String> _pushedViewerCandidates = {};
  final Set<String> _seenCameraCandidates = {};

  bool get _active => mounted && !_disposed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scannerController = _newScannerController();
    _rendererInitFuture = _initializeRenderer();
    _prepareScanner();
  }

  MobileScannerController _newScannerController() {
    return MobileScannerController(
      autoStart: false,
      detectionSpeed: DetectionSpeed.normal,
      facing: CameraFacing.back,
    );
  }

  Future<void> _initializeRenderer() async {
    try {
      await _remoteRenderer.initialize();
      _rendererInitialized = true;

      if (!_active || _rendererDisposeStarted) return;

      setState(() => _rendererReady = true);
    } catch (e) {
      if (_active) {
        setState(() => _status = 'Video renderer error: $e');
      }
    }
  }

  Future<void> _prepareScanner() async {
    if (!_active || _scannerStarting || _connected) return;

    _scannerStarting = true;

    try {
      final permission = await Permission.camera.request();

      if (!_active) return;

      if (!permission.isGranted) {
        setState(() {
          _scannerFailed = true;
          _scannerReady = false;
          _status = 'Camera permission allow karein';
        });
        return;
      }

      setState(() {
        _scannerFailed = false;
        _scannerPaused = false;
        _scannerReady = true;
        _status = 'QR code camera ke saamne rakhein';
      });

      // Wait until the MobileScanner widget has attached this controller
      // to the platform view before starting the native camera.
      await WidgetsBinding.instance.endOfFrame;

      if (!_active || _scannerPaused || _connected) return;

      await _startScanner();
    } catch (e) {
      if (_active) {
        setState(() {
          _scannerFailed = true;
          _scannerReady = false;
          _status = 'Camera start error: $e';
        });
      }
    } finally {
      _scannerStarting = false;
    }
  }

  Future<void> _startScanner() async {
    if (!_active || _scannerPaused || _connected) return;

    final controller = _scannerController;
    if (controller == null) return;

    try {
      await controller.start().timeout(
        const Duration(seconds: 15),
      );

      if (!_active) return;

      setState(() {
        _scannerFailed = false;
        _scannerReady = true;
        _status = 'QR code scan karein';
      });
    } catch (e) {
      if (!_active) return;

      setState(() {
        _scannerFailed = true;
        _status = 'QR camera start nahi hua. Retry dabayein.';
      });
    }
  }

  Future<void> _retryScanner() async {
    if (!_active || _busy || _connected) return;

    setState(() {
      _scannerPaused = true;
      _scannerReady = false;
      _scannerFailed = false;
      _status = 'Camera dobara start ho raha hai...';
    });

    final oldController = _scannerController;
    _scannerController = null;

    try {
      await oldController?.stop();
      await oldController?.dispose();
    } catch (_) {}

    // Give Android CameraX time to release the old camera before reopening it.
    await Future<void>.delayed(const Duration(milliseconds: 400));

    if (!_active) return;

    _scannerController = _newScannerController();
    _scannerStarting = false;

    setState(() {
      _scannerPaused = false;
    });

    await _prepareScanner();
  }

  void _onBarcodeDetect(BarcodeCapture capture) {
    if (!_active || _busy || _scannerPaused || _connected) return;

    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue?.trim();

      if (value == null || value.isEmpty) continue;

      if (!RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(value)) {
        continue;
      }

      _scannerPaused = true;
      _tokenController.text = value;
      _requestPairing(value);
      return;
    }
  }

  void _onScannerError(
    BuildContext context,
    MobileScannerException error,
    Widget? child,
  ) {
    if (!_active) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_active || _connected) return;

      setState(() {
        _scannerFailed = true;
        _status =
            'QR Scanner error (${error.errorCode.name}). Retry karein.';
      });
    });
  }

  Future<void> _requestPairing(String rawToken) async {
    final token = rawToken.trim().toLowerCase();

    if (_busy) return;

    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(token)) {
      setState(() {
        _status = 'Token 32-character hex hona chahiye';
      });
      return;
    }

    setState(() {
      _busy = true;
      _scannerPaused = true;
      _activeToken = token;
      _approved = false;
      _connected = false;
      _sessionId = null;
      _status = 'Firebase connection ho raha hai...';
    });

    _pollTimer?.cancel();
    _candidateTimer?.cancel();

    try {
      try {
        await _scannerController?.stop();
      } catch (_) {}

      await _resetConnection();

      if (!_active) return;

      User? user = FirebaseAuth.instance.currentUser;

      if (user == null) {
        final credential = await FirebaseAuth.instance
            .signInAnonymously()
            .timeout(const Duration(seconds: 20));
        user = credential.user;
      }

      if (user == null) {
        throw Exception('Firebase authentication nahi hua');
      }

      final viewerUid = user.uid;

      setState(() {
        _status = 'Pairing invite check ho raha hai...';
      });

      final invite = await FirebaseSignaling.getJson(
        'pairingInvites/$token',
      ).timeout(const Duration(seconds: 15));

      if (!_active) return;

      if (invite == null) {
        throw Exception('Invite nahi mila ya expire ho gaya');
      }

      final expiresAt =
          (invite['expiresAt'] as num?)?.toInt() ?? 0;

      if (expiresAt <= DateTime.now().millisecondsSinceEpoch) {
        throw Exception('Pairing token expire ho gaya');
      }

      if (invite['status'] != 'waiting') {
        throw Exception('Camera invite active nahi hai');
      }

      if (invite['cameraUid'] == viewerUid) {
        throw Exception('Camera aur Viewer alag devices hone chahiye');
      }

      final request = <String, dynamic>{
        'viewerUid': viewerUid,
        'status': 'approval_pending',
        'requestedAt': DateTime.now().millisecondsSinceEpoch,
      };

      final result = await FirebaseSignaling.putJson(
        'pairingRequests/$token/$viewerUid',
        request,
      ).timeout(const Duration(seconds: 15));

      if (!_active) return;

      if (!result) {
        throw Exception(
          'Pairing request fail hua. Firebase Rules check karein',
        );
      }

      setState(() {
        _busy = false;
        _status = 'Request bhej di. Camera phone par Approve karein...';
      });

      _startApprovalPolling(token, viewerUid);
    } catch (e) {
      if (!_active) return;

      setState(() {
        _busy = false;
        _status = 'Pairing error: $e';
        _scannerFailed = true;
      });
    }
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
    if (!_active || _polling || _activeToken != token) return;

    _polling = true;

    try {
      final request = await FirebaseSignaling.getJson(
        'pairingRequests/$token/$viewerUid',
      ).timeout(const Duration(seconds: 12));

      if (!_active || _activeToken != token) return;

      final status = request?['status'];

      if (status == 'rejected') {
        _pollTimer?.cancel();
        _candidateTimer?.cancel();

        setState(() {
          _approved = false;
          _status = 'Camera phone ne request reject kar di';
        });
        return;
      }

      if (status != 'approved') {
        if (_active) {
          setState(() {
            _status = 'Camera phone par approval ka wait hai...';
          });
        }
        return;
      }

      if (!_approved) {
        setState(() {
          _approved = true;
          _status = 'Approved! Camera par LIVE start karein...';
        });
      }

      await _connectWebRtc(token, viewerUid);
    } catch (e) {
      if (_active) {
        setState(() {
          _status = 'Connection check error: $e';
        });
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _resetConnection() async {
    final oldConnection = _peerConnection;
    _peerConnection = null;

    _candidateTimer?.cancel();

    try {
      await oldConnection?.close();
    } catch (_) {}

    if (!_active) return;

    if (_rendererReady && !_rendererDisposeStarted) {
      try {
        _remoteRenderer.srcObject = null;
      } catch (_) {}
    }

    _pushedViewerCandidates.clear();
    _seenCameraCandidates.clear();

    _remoteDescSet = false;
    _connecting = false;
    _connected = false;
  }

  Future<void> _connectWebRtc(
    String token,
    String viewerUid,
  ) async {
    if (!_active || _connecting || _activeToken != token) return;

    _connecting = true;

    try {
      final rawSession = await FirebaseSignaling.getRawJson(
        'webrtcSessions/$token/currentSessionId',
      );

      if (!_active) return;

      final newSessionId =
          rawSession is String ? rawSession : null;

      if (newSessionId == null || newSessionId.isEmpty) {
        if (!_connected) {
          setState(() {
            _status = 'Approved. Camera phone par LIVE dabayein...';
          });
        }
        return;
      }

      if (_sessionId != newSessionId) {
        await _resetConnection();

        if (!_active || _activeToken != token) return;

        _sessionId = newSessionId;
      }

      final sessionPath =
          'webrtcSessions/$token/sessions/$newSessionId';

      final offer = await FirebaseSignaling.getJson(
        '$sessionPath/offer',
      );

      // A new pairing/session may have replaced this request while the
      // Firebase read was in flight. Never apply an old offer to a new PC.
      if (!_active ||
          _activeToken != token ||
          _sessionId != newSessionId) {
        return;
      }

      if (offer == null || offer['sdp'] == null) {
        if (!_connected) {
          setState(() {
            _status = 'Camera LIVE offer ka wait hai...';
          });
        }
        return;
      }

      if (_peerConnection == null) {
        await _createPeerConnection(
          sessionPath,
          viewerUid,
          token,
          newSessionId,
        );
      }

      final pc = _peerConnection;
      if (pc == null ||
          !_active ||
          _activeToken != token ||
          _sessionId != newSessionId) {
        return;
      }

      if (!_remoteDescSet) {
        await pc.setRemoteDescription(
          RTCSessionDescription(
            offer['sdp'] as String,
            offer['type'] as String? ?? 'offer',
          ),
        );

        if (!_active ||
            _activeToken != token ||
            _sessionId != newSessionId ||
            !identical(pc, _peerConnection)) {
          return;
        }

        _remoteDescSet = true;

        final answer = await pc.createAnswer();
        if (!_active ||
            _activeToken != token ||
            _sessionId != newSessionId ||
            !identical(pc, _peerConnection)) {
          return;
        }

        await pc.setLocalDescription(answer);
        if (!_active ||
            _activeToken != token ||
            _sessionId != newSessionId ||
            !identical(pc, _peerConnection)) {
          return;
        }

        final answerResult = await FirebaseSignaling.putJson(
          '$sessionPath/answer',
          {
            'type': 'answer',
            'sdp': answer.sdp,
            'senderUid': viewerUid,
            'createdAt': DateTime.now().millisecondsSinceEpoch,
          },
        );

        if (!answerResult) {
          throw Exception('WebRTC answer Firebase par save nahi hua');
        }

        if (!_active ||
            _activeToken != token ||
            _sessionId != newSessionId ||
            !identical(pc, _peerConnection)) {
          return;
        }

        _startCandidatePolling(sessionPath);
      } else {
        await _readCameraCandidates(sessionPath);
      }
    } catch (e) {
      if (_active) {
        setState(() {
          _status = 'LIVE connection error: $e';
        });
      }
    } finally {
      _connecting = false;
    }
  }
    Future<void> _createPeerConnection(
    String sessionPath,
    String viewerUid,
    String expectedToken,
    String expectedSessionId,
  ) async {
    final pc = await createPeerConnection(kFreeRtcConfig);

    // Creating the native peer connection is asynchronous. Pairing may have
    // been stopped or switched to another session during that time.
    if (!_active ||
        _activeToken != expectedToken ||
        _sessionId != expectedSessionId) {
      await pc.close();
      return;
    }

    _peerConnection = pc;

    pc.onTrack = (RTCTrackEvent event) {
      if (!_active ||
          !_rendererReady ||
          _rendererDisposeStarted ||
          event.streams.isEmpty) {
        return;
      }

      try {
        _remoteRenderer.srcObject = event.streams.first;
      } catch (_) {
        return;
      }

      setState(() {
        _connected = true;
        _status = 'LIVE CONNECTED';
      });
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      if (!_active) return;

      if (state ==
          RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        setState(() {
          _connected = true;
          _status = 'LIVE CONNECTED';
        });
      } else if (state ==
          RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        setState(() {
          _connected = false;
          _status = 'LIVE connection failed. Reconnecting...';
        });
      } else if (state ==
          RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        setState(() {
          _connected = false;
          _status = 'LIVE disconnected. Reconnecting...';
        });
      }
    };

    pc.onIceCandidate = (RTCIceCandidate candidate) async {
      if (!_active || candidate.candidate == null) return;

      final sdpMid = candidate.sdpMid ?? '';
      final index = candidate.sdpMLineIndex ?? 0;

      final key = '$sdpMid:$index:${candidate.candidate}';

      if (!_pushedViewerCandidates.add(key)) return;

      try {
        final pushed = await FirebaseSignaling.postJson(
          '$sessionPath/viewerCandidates',
          {
            'sdpMid': sdpMid,
            'sdpMLineIndex': index,
            'candidate': candidate.candidate,
            'senderUid': viewerUid,
          },
        );

        // postJson reports Firebase/HTTP failures with null, not exceptions.
        if (pushed == null) {
          _pushedViewerCandidates.remove(key);
        }
      } catch (_) {
        _pushedViewerCandidates.remove(key);
      }
    };
  }

  void _startCandidatePolling(String sessionPath) {
    _candidateTimer?.cancel();

    _candidateTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _readCameraCandidates(sessionPath),
    );

    _readCameraCandidates(sessionPath);
  }

  Future<void> _readCameraCandidates(String sessionPath) async {
    final pc = _peerConnection;
    if (!_active || pc == null || !_remoteDescSet) return;

    try {
      final candidates = await FirebaseSignaling.getJson(
        '$sessionPath/cameraCandidates',
      ).timeout(const Duration(seconds: 10));

      // The Firebase read is asynchronous: the peer connection may have
      // changed while it was in flight. Keep candidates bound to the
      // connection that requested them.
      if (!_active || !identical(pc, _peerConnection) || candidates == null) {
        return;
      }

      for (final entry in candidates.entries) {
        if (!_active || !identical(pc, _peerConnection)) return;
        if (_seenCameraCandidates.contains(entry.key)) continue;

        if (entry.value is! Map) continue;

        final data = Map<String, dynamic>.from(
          entry.value as Map,
        );

        final candidateText = data['candidate'] as String?;

        if (candidateText == null || candidateText.isEmpty) {
          continue;
        }

        try {
          await pc.addCandidate(
            RTCIceCandidate(
              candidateText,
              data['sdpMid'] as String? ?? '',
              (data['sdpMLineIndex'] as num?)?.toInt() ?? 0,
            ),
          );

          _seenCameraCandidates.add(entry.key);
        } catch (_) {
          // Candidate ko agle polling cycle mein dobara try karein.
        }
      }
    } catch (_) {
      // Next polling cycle will retry.
    }
  }

  Future<void> _stopPairing() async {
    _pollTimer?.cancel();
    _candidateTimer?.cancel();

    await _resetConnection();

    if (!_active) return;

    setState(() {
      _activeToken = null;
      _sessionId = null;
      _approved = false;
      _connected = false;
      _busy = false;
      _scannerPaused = false;
      _scannerFailed = false;
      _status = 'QR scan karein ya token paste karein';
    });

    await _retryScanner();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_active) return;

    if (state == AppLifecycleState.paused) {
      _scannerController?.stop();
    } else if (state == AppLifecycleState.resumed &&
        !_connected &&
        !_busy &&
        _activeToken == null) {
      _retryScanner();
    }
  }
    @override
  void dispose() {
    _disposed = true;

    WidgetsBinding.instance.removeObserver(this);

    _pollTimer?.cancel();
    _candidateTimer?.cancel();

    _tokenController.dispose();

    final controller = _scannerController;
    _scannerController = null;

    if (controller != null) {
      controller.stop().catchError((_) {});
      controller.dispose();
    }

    final peerConnection = _peerConnection;
    _peerConnection = null;

    if (peerConnection != null) {
      peerConnection.onTrack = null;
      peerConnection.onIceCandidate = null;
      peerConnection.onConnectionState = null;
    }

    _disposeRendererSafely(peerConnection);

    super.dispose();
  }

  Future<void> _disposeRendererSafely(
    RTCPeerConnection? peerConnection,
  ) async {
    if (_rendererDisposeStarted) return;
    _rendererDisposeStarted = true;

    try {
      await peerConnection?.close();
    } catch (_) {}

    try {
      await _rendererInitFuture;
    } catch (_) {}

    if (!_rendererInitialized) return;

    try {
      _remoteRenderer.srcObject = null;
    } catch (_) {}

    try {
      await _remoteRenderer.dispose();
    } catch (_) {}
  }

  Widget _buildScannerArea() {
    if (_connected && _rendererReady) {
      return RTCVideoView(
        _remoteRenderer,
        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
      );
    }

    if (_scannerFailed || !_scannerReady || _scannerPaused) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.qr_code_scanner,
                color: Colors.amber,
                size: 64,
              ),
              const SizedBox(height: 18),
              Text(
                _status,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.amber,
                  fontSize: 18,
                ),
              ),
              const SizedBox(height: 20),
              if (!_busy && !_connected)
                ElevatedButton.icon(
                  onPressed: _retryScanner,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry Scanner'),
                ),
            ],
          ),
        ),
      );
    }

    final controller = _scannerController;

    if (controller == null) {
      return const Center(
        child: CircularProgressIndicator(),
      );
    }

    return MobileScanner(
      controller: controller,
      onDetect: _onBarcodeDetect,
      errorBuilder: (context, error, child) {
        _onScannerError(context, error, child);
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.qr_code_scanner,
                color: Colors.amber,
                size: 60,
              ),
              const SizedBox(height: 16),
              const Text(
                'QR Scanner error. Retry karein.',
                style: TextStyle(color: Colors.amber),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: _retryScanner,
                child: const Text('Retry Scanner'),
              ),
            ],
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
        actions: [
          if (_activeToken != null)
            IconButton(
              onPressed: _stopPairing,
              icon: const Icon(Icons.close),
              tooltip: 'Stop Pairing',
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              flex: 3,
              child: Container(
                width: double.infinity,
                color: Colors.black,
                child: _buildScannerArea(),
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              color: Colors.black87,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _status,
                    style: const TextStyle(
                      color: Colors.amber,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _tokenController,
                          enabled: !_busy && !_connected,
                          textCapitalization: TextCapitalization.none,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            hintText: 'Paste 32-character invite token',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        onPressed: _busy || _connected
                            ? null
                            : () => _requestPairing(
                                  _tokenController.text,
                                ),
                        child: Text(_busy ? 'WAIT...' : 'Pair'),
                      ),
                    ],
                  ),
                  if (_approved && !_connected) ...[
                    const SizedBox(height: 10),
                    const Text(
                      'Camera phone par LIVE button dabayein.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white70),
                    ),
                  ],
                  if (_connected) ...[
                    const SizedBox(height: 10),
                    ElevatedButton.icon(
                      onPressed: _stopPairing,
                      icon: const Icon(Icons.stop),
                      label: const Text('Disconnect LIVE'),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
  
