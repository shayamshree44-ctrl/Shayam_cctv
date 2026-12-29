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
  final MobileScannerController _scannerController = MobileScannerController(
    autoStart: false,
    detectionSpeed: DetectionSpeed.normal,
    facing: CameraFacing.back,
  );

  String _status = 'कैमरा QR स्कैन करें या इनवाइट टोकन पेस्ट करें';

  bool _busy = false;
  bool _approved = false;
  bool _connected = false;
  bool _scannerPaused = false;
  bool _connecting = false;
  bool _remoteDescSet = false;
  bool _rendererReady = false;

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
    _initRenderer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _startScannerSafely();
    });
  }

  Future<void> _startScannerSafely() async {
    if (_scannerPaused || _connected || !mounted) return;
    try {
      final status = await Permission.camera.request();
      if (!status.isGranted) {
        if (mounted) {
          setState(() {
            _status = 'कैमरा परमिशन दें या नीचे टोकन पेस्ट करें';
          });
        }
        return;
      }
      await _scannerController.start();
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'स्कैनर स्टार्ट नहीं हुआ: $e');
      }
    }
  }

  Future<void> _initRenderer() async {
    try {
      await _remoteRenderer.initialize();
      if (mounted) {
        setState(() => _rendererReady = true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'रेंडरर एरर: $e');
      }
    }
  }

  Future<void> _requestPairing(String rawToken) async {
    final token = rawToken.trim();
    if (token.isEmpty || _busy) return;

    if (!RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(token)) {
      setState(
        () => _status = 'गलत टोकन फ़ॉर्मैट (32 अक्षर का हेक्स टोकन चाहिए)',
      );
      return;
    }

    User? user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      try {
        final cred = await FirebaseAuth.instance.signInAnonymously();
        user = cred.user;
      } catch (_) {
        user = null;
      }
    }

    final viewerUid = user?.uid;
    if (viewerUid == null) {
      if (mounted) {
        setState(() => _status = 'Firebase Auth उपलब्ध नहीं है');
      }
      return;
    }

    _pollTimer?.cancel();
    await _resetConnection();

    if (!mounted) return;

    try {
      await _scannerController.stop();
    } catch (_) {}

    setState(() {
      _busy = true;
      _activeToken = token;
      _approved = false;
      _connected = false;
      _sessionId = null;
      _scannerPaused = true;
      _status = 'इनवाइट चेक हो रहा है...';
    });

    final invite = await FirebaseSignaling.getJson('pairingInvites/$token');
    if (!mounted) return;

    if (invite == null) {
      setState(() {
        _busy = false;
        _status = 'टोकन गलत है या समाप्त हो चुका है';
      });
      return;
    }

    final expiresAt = (invite['expiresAt'] as num?)?.toInt() ?? 0;
    if (DateTime.now().millisecondsSinceEpoch > expiresAt) {
      setState(() {
        _busy = false;
        _status = 'इनवाइट समाप्त हो चुका है';
      });
      return;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final ok = await FirebaseSignaling.putJson(
      'pairingRequests/$token/$viewerUid',
      {
        'viewerUid': viewerUid,
        'status': 'approval_pending',
        'requestedAt': now,
      },
    );

    if (!mounted) return;

    if (!ok) {
      setState(() {
        _busy = false;
        _status = 'रिक्वेस्ट भेजने में एरर (Firebase DB रूल्स चेक करें)';
      });
      return;
    }

    setState(() {
      _busy = false;
      _status = 'रिक्वेस्ट भेज दी गई। कैमरा फ़ोन पर Approve करें...';
    });

    _pollTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) async {
        if (!mounted || _activeToken != token) return;

        final reqData = await FirebaseSignaling.getJson(
          'pairingRequests/$token/$viewerUid',
        );
        if (!mounted || _activeToken != token) return;

        final status = reqData?['status'] as String?;

        if (status == 'rejected') {
          _pollTimer?.cancel();
          setState(() {
            _approved = false;
            _status = 'कैमरा फ़ोन ने पेयरिंग रिजेक्ट कर दी';
          });
          return;
        }

        if (status == 'approved' && !_approved) {
          setState(() {
            _approved = true;
            _status = 'अप्रूव हो गया! लाइव WebRTC जुड़ रहा है...';
          });
        }

        if (_approved && !_connected) {
          await _connectWebRtc(token, viewerUid);
        }
      },
    );
  }

  Future<void> _resetConnection() async {
    final oldConnection = _peerConnection;
    _peerConnection = null;

    try {
      await oldConnection?.close();
    } catch (_) {}

    _remoteRenderer.srcObject = null;
    _pushedViewerCandidates.clear();
    _seenCameraCandidates.clear();
    _remoteDescSet = false;
    _connecting = false;
  }

  Future<void> _connectWebRtc(String token, String viewerUid) async {
    if (_connecting || !mounted) return;
    _connecting = true;

    try {
      final currentSessionRaw = await FirebaseSignaling.getRawJson(
        'webrtcSessions/$token/currentSessionId',
      );
      if (!mounted) return;

      final sessionId =
          currentSessionRaw is String ? currentSessionRaw : null;
      if (sessionId == null || sessionId.isEmpty) return;

      if (_sessionId != sessionId) {
        await _resetConnection();
        if (!mounted) return;

        _sessionId = sessionId;
        setState(() {
          _connected = false;
          _status = 'नया सेशन मिला। कनेक्ट हो रहा है...';
        });
      }

      final sessionPath = 'webrtcSessions/$token/sessions/$sessionId';
      final offerMap = await FirebaseSignaling.getJson('$sessionPath/offer');
      if (!mounted || offerMap == null || offerMap['sdp'] == null) {
        return;
      }

      if (_peerConnection == null) {
        final pc = await createPeerConnection(kFreeRtcConfig);
        _peerConnection = pc;

        pc.onTrack = (RTCTrackEvent event) {
          if (event.streams.isNotEmpty && mounted) {
            _remoteRenderer.srcObject = event.streams.first;
            setState(() {
              _connected = true;
              _status = 'लाइव स्ट्रीम कनेक्ट हो गई';
            });
          }
        };

        pc.onIceCandidate = (RTCIceCandidate candidate) async {
          if (candidate.candidate == null) return;

          final sdpMid = candidate.sdpMid ?? '';
          final sdpMLineIndex = candidate.sdpMLineIndex ?? 0;
          final key = '$sdpMid:$sdpMLineIndex:${candidate.candidate}';

          if (_pushedViewerCandidates.add(key)) {
            await FirebaseSignaling.postJson(
              '$sessionPath/viewerCandidates',
              {
                'sdpMid': sdpMid,
                'sdpMLineIndex': sdpMLineIndex,
                'candidate': candidate.candidate,
                'senderUid': viewerUid,
              },
            );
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
        _remoteDescSet = true;

        final answer = await pc.createAnswer();
        await pc.setLocalDescription(answer);

        await FirebaseSignaling.putJson(
          '$sessionPath/answer',
          {
            'type': 'answer',
            'sdp': answer.sdp,
            'senderUid': viewerUid,
            'createdAt': DateTime.now().millisecondsSinceEpoch,
          },
        );
      }

      final camCandidates = await FirebaseSignaling.getJson(
        '$sessionPath/cameraCandidates',
      );

      if (camCandidates != null && _peerConnection != null) {
        for (final entry in camCandidates.entries) {
          if (_seenCameraCandidates.contains(entry.key)) continue;
          if (entry.value is! Map) continue;

          final c = Map<String, dynamic>.from(entry.value as Map);
          final candStr = c['candidate'] as String?;
          if (candStr == null || candStr.isEmpty) continue;

          await _peerConnection!.addCandidate(
            RTCIceCandidate(
              candStr,
              c['sdpMid'] as String? ?? '',
              (c['sdpMLineIndex'] as num?)?.toInt() ?? 0,
            ),
          );
          _seenCameraCandidates.add(entry.key);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'WebRTC एरर: $e');
      }
    } finally {
      _connecting = false;
    }
  }

  void _onBarcodeDetect(BarcodeCapture capture) {
    if (_scannerPaused || _busy) return;

    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value != null && value.trim().isNotEmpty) {
        _scannerPaused = true;
        _tokenController.text = value.trim();
        _requestPairing(value.trim());
        break;
      }
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _scannerController.dispose();
    _tokenController.dispose();
    _peerConnection?.close().catchError((_) {});
    _remoteRenderer.srcObject = null;
    _remoteRenderer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Live Pair (QR Scan)'),
      ),
      body: Column(
        children: [
          Expanded(
            flex: 3,
            child: _connected && _rendererReady
                ? RTCVideoView(
                    _remoteRenderer,
                    objectFit:
                        RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                  )
                : MobileScanner(
                    controller: _scannerController,
                    onDetect: _onBarcodeDetect,
                    errorBuilder: (context, error, child) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'QR स्कैनर चालू नहीं हो पाया (${error.errorCode.name}).\nनीचे टोकन पेस्ट करके Pair दबाएँ।',
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.amber),
                              ),
                              const SizedBox(height: 12),
                              ElevatedButton.icon(
                                onPressed: () async {
                                  _scannerPaused = false;
                                  try {
                                    await _scannerController.stop();
                                  } catch (_) {}
                                  await _startScannerSafely();
                                },
                                icon: const Icon(Icons.refresh),
                                label: const Text('Retry Scanner'),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          Container(
            padding: const EdgeInsets.all(14),
            color: Colors.black87,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _status,
                  style: const TextStyle(color: Colors.amber, fontSize: 13),
                ),
                if (_activeToken != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Session: ${_sessionId ?? 'pending'}',
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _tokenController,
                        decoration: const InputDecoration(
                          hintText: 'Paste invite token',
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
                              _scannerPaused = true;
                              _requestPairing(_tokenController.text);
                            },
                      child: const Text('Pair'),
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
