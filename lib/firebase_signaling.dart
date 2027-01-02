
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:path_provider/path_provider.dart';

const Map<String, dynamic> kFreeRtcConfig = {
  'iceServers': [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
    {'urls': 'stun:stun2.l.google.com:19302'},
  ],
};

/// Main recording folder.
Future<Directory> getShyamSaveDirectory() async {
  if (Platform.isAndroid) {
    final dir = Directory(
      '/storage/emulated/0/Movies/ShyamCCTV_Recordings',
    );

    try {
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
    } catch (_) {}

    return dir;
  }

  final fallback = await getApplicationDocumentsDirectory();
  final dir = Directory(
    '${fallback.path}/ShyamCCTV_Recordings',
  );

  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }

  return dir;
}

/// Returns possible folders where recordings may exist.
/// Playback checks these folders without assuming that
/// Android public Movies access is always available.
Future<List<Directory>> getShyamRecordingDirectories() async {
  final directories = <Directory>[];

  void addDirectory(Directory? dir) {
    if (dir == null) return;

    if (!directories.any((item) => item.path == dir.path)) {
      directories.add(dir);
    }
  }

  if (Platform.isAndroid) {
    addDirectory(
      Directory(
        '/storage/emulated/0/Movies/ShyamCCTV_Recordings',
      ),
    );

    try {
      addDirectory(await getExternalStorageDirectory());
    } catch (_) {}

    try {
      addDirectory(await getTemporaryDirectory());
    } catch (_) {}

    try {
      addDirectory(await getApplicationDocumentsDirectory());
    } catch (_) {}
  } else {
    try {
      final documents = await getApplicationDocumentsDirectory();
      addDirectory(
        Directory('${documents.path}/ShyamCCTV_Recordings'),
      );
      addDirectory(documents);
    } catch (_) {}

    try {
      addDirectory(await getTemporaryDirectory());
    } catch (_) {}
  }

  return directories;
}

class FirebaseSignaling {
  static String? get _databaseUrl {
    final url = Firebase.app().options.databaseURL;

    if (url == null || url.isEmpty) {
      return null;
    }

    return url.endsWith('/')
        ? url.substring(0, url.length - 1)
        : url;
  }

  static Future<String?> _idToken() async {
    final user = FirebaseAuth.instance.currentUser;

    if (user == null) {
      return null;
    }

    return user.getIdToken();
  }

  static Uri? _buildUri(String path, String? token) {
    final base = _databaseUrl;

    if (base == null) {
      return null;
    }

    final clean = path.startsWith('/')
        ? path.substring(1)
        : path;

    final query = token != null
        ? '?auth=${Uri.encodeQueryComponent(token)}'
        : '';

    return Uri.parse('$base/$clean.json$query');
  }

  static Future<bool> putJson(
    String path,
    Object? data,
  ) async {
    final token = await _idToken();
    final uri = _buildUri(path, token);

    if (uri == null) return false;

    final client = HttpClient();

    try {
      final req = await client.putUrl(uri);
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(data));

      final res = await req.close();
      await res.drain<void>();

      return res.statusCode >= 200 &&
          res.statusCode < 300;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  static Future<String?> postJson(
    String path,
    Object? data,
  ) async {
    final token = await _idToken();
    final uri = _buildUri(path, token);

    if (uri == null) return null;

    final client = HttpClient();

    try {
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(data));

      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();

      if (res.statusCode < 200 ||
          res.statusCode >= 300) {
        return null;
      }

      final decoded = jsonDecode(body);

      if (decoded is Map && decoded['name'] is String) {
        return decoded['name'] as String;
      }

      return null;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  static Future<Map<String, dynamic>?> getJson(
    String path,
  ) async {
    final token = await _idToken();
    final uri = _buildUri(path, token);

    if (uri == null) return null;

    final client = HttpClient();

    try {
      final req = await client.getUrl(uri);
      final res = await req.close();

      final body = await res.transform(utf8.decoder).join();

      if (res.statusCode < 200 ||
          res.statusCode >= 300) {
        return null;
      }

      if (body.isEmpty || body == 'null') {
        return null;
      }

      final decoded = jsonDecode(body);

      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }

      return null;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  static Future<dynamic> getRawJson(
    String path,
  ) async {
    final token = await _idToken();
    final uri = _buildUri(path, token);

    if (uri == null) return null;

    final client = HttpClient();

    try {
      final req = await client.getUrl(uri);
      final res = await req.close();

      final body = await res.transform(utf8.decoder).join();

      if (res.statusCode < 200 ||
          res.statusCode >= 300) {
        return null;
      }

      if (body.isEmpty || body == 'null') {
        return null;
      }

      return jsonDecode(body);
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  static Future<bool> deletePath(String path) async {
    final token = await _idToken();
    final uri = _buildUri(path, token);

    if (uri == null) return false;

    final client = HttpClient();

    try {
      final req = await client.deleteUrl(uri);
      final res = await req.close();

      await res.drain<void>();

      return res.statusCode >= 200 &&
          res.statusCode < 300;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }
}
