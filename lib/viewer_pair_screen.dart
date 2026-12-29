import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'firebase_signaling.dart';

class ViewerPairScreen extends StatefulWidget {
  const ViewerPairScreen({super.key});

  @override
  State<ViewerPairScreen> createState() => _ViewerPairScreenState();
}

class _ViewerPairScreenState extends State<ViewerPairScreen> {
  final TextEditingController _tokenController = TextEditingController();
  final MobileScannerController _scannerController = MobileScannerController();

  String _status = 'Scan camera QR or paste invite token';
  bool _busy = false;
  bool _approved = false;
  bool _connected = false;
  bool _scannerPaused = false;
  String? _activeToken;
  String? _sessionId;

  Timer? _pollTimer;
  RTCPeerConnection? _peerConnection;
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  final Set<String> _pushedViewerCandidates = {};
  final Set<String> _seenCameraCandidates = {};
  bool _remoteDescSet = false;
  bool _rendererReady = false;

  @override
  void initState() {
    super.initState();
    _initRenderer();
  }

  Future<void> _initRenderer() async {
    await _remoteRenderer.initialize();
    if (mounted) {
      setState(() => _rendererReady = true);
    }
  }

  Future<void> _requestPairing(String rawToken) async {
    final token = rawToken.trim();
    if (token.isEmpty || _busy) return;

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
      setState(() => _status = 'Firebase Auth unavailable');
      return;
    }

    setState(() {
      _busy = true;
      _activeToken = token;
      _approved = false;
      _connected = false;
      _status = 'Checking invite...';
    });

    final invite = await FirebaseSignaling.getJson('pairingInvites/$token');
    if (invite == null) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = 'Invalid or expired invite token';
        });
      }
      return;
    }

    final expiresAt = (invite['expiresAt'] as num?)?.toInt() ?? 0;
    if (DateTime.now().millisecondsSinceEpoch > expiresAt) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = 'Invite expired';
        });
      }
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

    if (!ok) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = 'Failed to send request (check DB rules)';
        });
      }
      return;
    }

    if (mounted) {
      setState(() {
        _busy = false;
        _status = 'Request sent. Waiting for camera approval...';
      });
    }

    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final reqData =
          await FirebaseSignaling.getJson('pairingRequests/$token/$viewerUid');
      final status = reqData?['status'] as String?;

      if (status == 'rejected') {
        _pollTimer?.cancel();
        if (mounted) {
          setState(() {
            _approved = false;
            _status = 'Pairing rejected by camera device';
          });
        }
        return;
      }

      if (status == 'approved' && !_approved) {
        if (mounted) {
          setState(() {
            _approved = true;
            _status = 'Approved! Connecting live WebRTC...';
          });
        }
        await _connectWebRtc(token, viewerUid);
      } else if (_approved && !_connected) {
        await _connectWebRtc(token, viewerUid);
      }
    });
  }

  Future<void> _connectWebRtc(String token, String viewerUid) async {
    final currentSessionRaw = await FirebaseSignaling.getRawJson(
      'webrtcSessions/$token/currentSessionId',
    );
    final sessionId = currentSessionRaw is String ? currentSessionRaw : null;
    if (sessionId == null || sessionId.isEmpty) return;

    _sessionId = sessionId;
    final sessionPath = 'webrtcSessions/$token/sessions/$sessionId';

    final offerMap = await FirebaseSignaling.getJson('$sessionPath/offer');
    if (offerMap == null || offerMap['sdp'] == null) return;

    if (_peerConnection == null) {
      _peerConnection = await createPeerConnection(kFreeRtcConfig);

      _peerConnection!.onTrack = (RTCTrackEvent event) {
        if (event.streams.isNotEmpty && mounted) {
          setState(() {
            _remoteRenderer.srcObject = event.streams.first;
            _connected = true;
            _status = 'Live stream connected';
          });
        }
      };

      _peerConnection!.onIceCandidate = (RTCIceCandidate candidate) async {
        if (candidate.candidate == null) return;
        final sdpMid = candidate.sdpMid ?? '';
        final sdpMLineIndex = candidate.sdpMLineIndex ?? 0;
        final key = '$sdpMid:$sdpMLineIndex:${candidate.candidate}';
        if (_pushedViewerCandidates.add(key)) {
          await FirebaseSignaling.postJson('$sessionPath/viewerCandidates', {
            'sdpMid': sdpMid,
            'sdpMLineIndex': sdpMLineIndex,
            'candidate': candidate.candidate,
            'senderUid': viewerUid,
          });
        }
      };
    }

    if (!_remoteDescSet) {
      await _peerConnection!.setRemoteDescription(
        RTCSessionDescription(
          offerMap['sdp'] as String,
          offerMap['type'] as String? ?? 'offer',
        ),
      );
      _remoteDescSet = true;

      final answer = await _peerConnection!.createAnswer();
      await _peerConnection!.setLocalDescription(answer);
      await FirebaseSignaling.putJson('$sessionPath/answer', {
        'type': 'answer',
        'sdp': answer.sdp,
        'senderUid': viewerUid,
        'createdAt': DateTime.now().millisecondsSinceEpoch,
      });
    }

    final camCandidates =
        await FirebaseSignaling.getJson('$sessionPath/cameraCandidates');
    if (camCandidates != null) {
      for (final entry in camCandidates.entries) {
        if (_seenCameraCandidates.add(entry.key) && entry.value is Map) {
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
      appBar: AppBar(title: const Text('Live Pair (QR Scan)')),
      body: Column(
        children: [
          Expanded(
            flex: 3,
            child: _connected && _rendererReady
                ? RTCVideoView(_remoteRenderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain)
                : MobileScanner(
                    controller: _scannerController,
                    onDetect: _onBarcodeDetect,
                    errorBuilder: (context, error, child) {
                      return Center(
                        child: Text(
                          'Scanner error: ${error.errorCode.name}',
                          style: const TextStyle(color: Colors.amber),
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
                      onPressed: () {
                        _scannerPaused = false;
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
