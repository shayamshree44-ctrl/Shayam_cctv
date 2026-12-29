import 'dart:convert';
import 'dart:io';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

const String kFirebaseDbUrl =
    'https://shyam-cctv-d462a-default-rtdb.asia-southeast1.firebasedatabase.app';

const Map<String, dynamic> kFreeRtcConfig = {
  'iceServers': [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
    {'urls': 'stun:stun2.l.google.com:19302'},
  ],
};

typedef JsonMap = Map<String, dynamic>;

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

  static Future<JsonMap?> getJson(String path) async {
    final res = await http.get(await _uri(path));
    if (res.statusCode != 200 || res.body == 'null') return null;
    final decoded = jsonDecode(res.body);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
    return null;
  }

  static Future<String?> getString(String path) async {
    final res = await http.get(await _uri(path));
    if (res.statusCode != 200 || res.body == 'null') return null;
    final decoded = jsonDecode(res.body);
    return decoded is String ? decoded : null;
  }
}
