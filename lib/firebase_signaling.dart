import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:path_provider/path_provider.dart';

const Map<String, dynamic> kFreeRtcConfig = {
  'iceServers': [
    {
      'urls': 'stun:stun.relay.metered.ca:80',
    },
    {
      'urls': 'turn:global.relay.metered.ca:80',
      'username': '331dbc23b832d51363778b02',
      'credential': '+yUeLZnRENF2asqu',
    },
    {
      'urls': 'turn:global.relay.metered.ca:80?transport=tcp',
      'username': '331dbc23b832d51363778b02',
      'credential': '+yUeLZnRENF2asqu',
    },
    {
      'urls': 'turn:global.relay.metered.ca:443',
      'username': '331dbc23b832d51363778b02',
      'credential': '+yUeLZnRENF2asqu',
    },
    {
      'urls': 'turns:global.relay.metered.ca:443?transport=tcp',
      'username': '331dbc23b832d51363778b02',
      'credential': '+yUeLZnRENF2asqu',
    },
  ],
};

Future<Directory> getShyamSaveDirectory() async {
  if (Platform.isAndroid) {
    final dir = Directory(
      '/storage/emulated/0/Movies/ShyamCCTV_Recordings',
    );

    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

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
