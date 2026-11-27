import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

void main() {
  runApp(const SpeakerReceiverApp());
}

class SpeakerReceiverApp extends StatelessWidget {
  const SpeakerReceiverApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF121212),
        colorScheme: const ColorScheme.dark(primary: Color(0xFF00C853)),
      ),
      home: const ReceiverHomePage(),
    );
  }
}

class ReceiverHomePage extends StatefulWidget {
  const ReceiverHomePage({super.key});

  @override
  State<ReceiverHomePage> createState() => _ReceiverHomePageState();
}

class _ReceiverHomePageState extends State<ReceiverHomePage> {
  RTCPeerConnection? _pc;
  String? _answerCode;
  String _status = 'PC ka Offer QR scan karein';
  bool _isScanning = false;
  bool _isProcessing = false;
  bool _isConnected = false;

  @override
  void initState() {
    super.initState();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'pc_speaker_channel',
        channelName: 'PC Speaker Audio',
        channelDescription: 'PC audio ko background mein chalu rakhne ke liye',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  Future<void> _startBackgroundAudio() async {
    // iOS par earpiece ke bajaye full media speaker quality enable karein
    if (Platform.isIOS) {
      await Helper.setAppleAudioConfiguration(
        AppleAudioConfiguration(
          appleAudioCategory: AppleAudioCategory.playback,
          appleAudioCategoryOptions: {
            AppleAudioCategoryOption.mixWithOthers,
            AppleAudioCategoryOption.allowBluetoothA2DP,
          },
        ),
      );
    } else if (Platform.isAndroid) {
      await FlutterForegroundTask.requestNotificationPermission();
      await FlutterForegroundTask.startService(
        notificationTitle: 'PC Speaker Connected',
        notificationText: 'PC ka audio play ho raha hai',
      );
    }
  }

  Future<void> _stopBackgroundAudio() async {
    if (Platform.isAndroid) {
      await FlutterForegroundTask.stopService();
    }
  }

  // PC ke pako.deflate (zlib) ke saath 100% compatible helpers
  String _decompressSdp(String b64) {
    final bytes = base64Decode(b64.trim());
    final inflated = zlib.decode(bytes);
    return utf8.decode(inflated);
  }

  String _compressSdp(String sdp) {
    final deflated = zlib.encode(utf8.encode(sdp));
    return base64Encode(deflated);
  }

  Future<void> _waitForIceGathering(RTCPeerConnection pc) async {
    if (pc.iceGatheringState ==
        RTCIceGatheringState.RTCIceGatheringStateComplete) {
      return;
    }
    final completer = Completer<void>();
    final timer = Timer(const Duration(seconds: 3), () {
      if (!completer.isCompleted) completer.complete();
    });
    pc.onIceGatheringState = (state) {
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
          !completer.isCompleted) {
        timer.cancel();
        completer.complete();
      }
    };
    await completer.future;
  }

  Future<void> _handleOfferQr(String compressedOffer) async {
    if (_isProcessing) return;
    setState(() {
      _isProcessing = true;
      _isScanning = false;
      _status = 'Offer mil gaya, Answer generate ho raha hai...';
    });

    try {
      await _pc?.close();

      final offerSdp = _decompressSdp(compressedOffer);

      _pc = await createPeerConnection({
        'iceServers': [
          {'urls': 'stun:stun.l.google.com:19302'},
        ],
      });

      _pc!.onConnectionState = (state) async {
        if (!mounted) return;
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          await Helper.setSpeakerphoneOn(true);
          await _startBackgroundAudio();
          setState(() {
            _isConnected = true;
            _status = 'Connected! PC audio phone par chal raha hai';
          });
        } else {
          if (state ==
                  RTCPeerConnectionState.RTCPeerConnectionStateDisconnected ||
              state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
              state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
            await _stopBackgroundAudio();
          }
          setState(() {
            _isConnected = false;
            _status = 'Connection: ${state.name}';
          });
        }
      };

      _pc!.onTrack = (event) async {
        if (event.track.kind == 'audio') {
          await Helper.setSpeakerphoneOn(true);
        }
      };

      await _pc!.setRemoteDescription(RTCSessionDescription(offerSdp, 'offer'));

      final answer = await _pc!.createAnswer();
      await _pc!.setLocalDescription(answer);
      await _waitForIceGathering(_pc!);

      final localDesc = await _pc!.getLocalDescription();
      final compressedAnswer = _compressSdp(localDesc!.sdp!);

      setState(() {
        _answerCode = compressedAnswer;
        _status = 'Answer ready! PC app mein paste ya scan karein.';
      });
    } catch (e) {
      setState(() {
        _status = 'Error: Invalid QR ya connection fail ($e)';
      });
    } finally {
      setState(() {
        _isProcessing = false;
      });
    }
  }

  Future<void> _resetConnection() async {
    await _stopBackgroundAudio();
    await _pc?.close();
    _pc = null;
    setState(() {
      _answerCode = null;
      _isConnected = false;
      _isScanning = false;
      _status = 'Disconnected. Dobara scan karne ke liye ready.';
    });
  }

  @override
  void dispose() {
    _stopBackgroundAudio();
    _pc?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Phone Speaker Receiver'),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _isConnected
                    ? const Color(0xFF1B5E20)
                    : const Color(0xFF1E1E1E),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                _status,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(height: 20),
            if (_isScanning)
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: MobileScanner(
                    onDetect: (capture) {
                      for (final barcode in capture.barcodes) {
                        final raw = barcode.rawValue;
                        if (raw != null && raw.isNotEmpty) {
                          _handleOfferQr(raw);
                          break;
                        }
                      }
                    },
                  ),
                ),
              )
            else if (_answerCode != null && !_isConnected)
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: QrImageView(
                          data: _answerCode!,
                          version: QrVersions.auto,
                          size: 240,
                        ),
                      ),
                      const SizedBox(height: 16),
                      ElevatedButton.icon(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: _answerCode!));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Answer code copy ho gaya!'),
                            ),
                          );
                        },
                        icon: const Icon(Icons.copy),
                        label: const Text('Copy Answer Code'),
                      ),
                    ],
                  ),
                ),
              )
            else if (_isConnected)
              const Expanded(
                child: Center(
                  child: Icon(
                    Icons.volume_up_rounded,
                    size: 110,
                    color: Color(0xFF00C853),
                  ),
                ),
              )
            else
              const Expanded(
                child: Center(
                  child: Icon(
                    Icons.qr_code_scanner_rounded,
                    size: 100,
                    color: Colors.white24,
                  ),
                ),
              ),
            const SizedBox(height: 20),
            if (!_isConnected)
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF00C853),
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: _isProcessing
                    ? null
                    : () => setState(() => _isScanning = !_isScanning),
                child: Text(
                  _isScanning ? 'Cancel Scan' : 'Scan PC Offer QR',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              )
            else
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.redAccent,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: _resetConnection,
                child: const Text(
                  'Disconnect',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
          ],
        ),
      ),
    );
  }
}