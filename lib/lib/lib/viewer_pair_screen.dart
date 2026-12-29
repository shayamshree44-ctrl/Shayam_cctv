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
  String? _pairedToken;
  bool _scannedOnce = false;
  bool _connecting = false;
  String _connStatus = 'Scan QR code from shop phone';

  RTCPeerConnection? _peerConnection;
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  Timer? _pollTimer;
  final Set<String> _seenCameraCandidates = {};
  final Set<String> _pushedViewerCandidates = {};

  @override
  void initState() {
    super.initState();
    _remoteRenderer.initialize();
  }

  Future<void> _requestAndConnect(String token) async {
    if (_connecting) return;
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
    if (uid == null) {
      setState(() => _connStatus = 'Auth failed');
      return;
    }

    setState(() {
      _connecting = true;
      _connStatus = 'Sending approval request...';
    });

    final reqPath = 'pairingRequests/$token/$uid';
    final existing = await FirebaseSignaling.getJson(reqPath);
    if (existing == null) {
      await FirebaseSignaling.putJson(reqPath, {
        'viewerUid': uid,
        'status': 'approval_pending',
        'requestedAt': DateTime.now().millisecondsSinceEpoch,
      });
    }

    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final req = await FirebaseSignaling.getJson(reqPath);
      final status = req?['status'] as String?;
      if (status == 'rejected') {
        _pollTimer?.cancel();
        if (mounted) {
          setState(() {
            _connecting = false;
            _connStatus = 'Request rejected by camera';
          });
        }
        return;
      }

      if (status != 'approved') {
        if (mounted) {
          setState(() => _connStatus = 'Waiting for camera approval...');
        }
        return;
      }

      if (_peerConnection == null) {
        await _connectWebRtc(token, uid);
      }
    });
  }

  Future<void> _connectWebRtc(String token, String uid) async {
    try {
      final sessionId = await FirebaseSignaling.getString(
        'webrtcSessions/$token/currentSessionId',
      );
      if (sessionId == null) {
        if (mounted) {
          setState(() => _connStatus = 'Approved. Waiting for Live...');
        }
        return;
      }

      final sessionPath = 'webrtcSessions/$token/sessions/$sessionId';
      final offerMap = await FirebaseSignaling.getJson('$sessionPath/offer');
      if (offerMap == null || offerMap['sdp'] == null) {
        if (mounted) {
          setState(() => _connStatus = 'Waiting for offer...');
        }
        return;
      }

      _peerConnection = await createPeerConnection(kFreeRtcConfig);
      _peerConnection!.onTrack = (RTCTrackEvent event) {
        if (event.streams.isNotEmpty) {
          _remoteRenderer.srcObject = event.streams.first;
          if (mounted) {
            setState(() => _connStatus = 'Live stream connected');
          }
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
            'senderUid': uid,
          });
        }
      };

      await _peerConnection!.setRemoteDescription(
        RTCSessionDescription(
          offerMap['sdp'] as String,
          offerMap['type'] as String? ?? 'offer',
        ),
      );

      final answer = await _peerConnection!.createAnswer();
      await _peerConnection!.setLocalDescription(answer);
      await FirebaseSignaling.putJson('$sessionPath/answer', {
        'type': 'answer',
        'sdp': answer.sdp,
        'senderUid': uid,
        'createdAt': DateTime.now().millisecondsSinceEpoch,
      });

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
    } catch (e) {
      if (mounted) setState(() => _connStatus = 'WebRTC error: $e');
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _peerConnection?.close().catchError((_) {});
    _remoteRenderer.srcObject = null;
    _remoteRenderer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasRemoteStream = _remoteRenderer.srcObject != null;

    return Scaffold(
      appBar: AppBar(title: const Text('Live Pair (QR Scan)')),
      body: Column(
        children: [
          Expanded(
            flex: 3,
            child: hasRemoteStream
                ? RTCVideoView(
                    _remoteRenderer,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                  )
                : MobileScanner(
                    errorBuilder: (context, error) {
                      return Center(
                        child: Text(
                          'Scanner error: ${error.errorCode.name}',
                          style: const TextStyle(color: Colors.amber),
                        ),
                      );
                    },
                    onDetect: (capture) {
                      if (_scannedOnce) return;
                      final raw = capture.barcodes.firstOrNull?.rawValue?.trim();
                      if (raw != null &&
                          RegExp(r'^[0-9a-f]{32}$').hasMatch(raw)) {
                        setState(() {
                          _pairedToken = raw;
                          _scannedOnce = true;
                        });
                        _requestAndConnect(raw);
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
                    _connStatus,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: hasRemoteStream ? Colors.greenAccent : Colors.amber,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (_pairedToken != null)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        ElevatedButton.icon(
                          onPressed: _connecting
                              ? null
                              : () => _requestAndConnect(_pairedToken!),
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('Retry'),
                        ),
                        const SizedBox(width: 12),
                        OutlinedButton.icon(
                          onPressed: () {
                            _pollTimer?.cancel();
                            _peerConnection?.close().catchError((_) {});
                            _peerConnection = null;
                            _remoteRenderer.srcObject = null;
                            _seenCameraCandidates.clear();
                            _pushedViewerCandidates.clear();
                            setState(() {
                              _pairedToken = null;
                              _scannedOnce = false;
                              _connecting = false;
                              _connStatus = 'Scan QR code from shop phone';
                            });
                          },
                          icon: const Icon(Icons.refresh),
                          label: const Text('Scan Again'),
                        ),
                      ],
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
