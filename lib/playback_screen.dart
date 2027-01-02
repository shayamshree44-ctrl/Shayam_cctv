
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'firebase_signaling.dart';

class PlaybackListScreen extends StatefulWidget {
  const PlaybackListScreen({super.key});

  @override
  State<PlaybackListScreen> createState() => _PlaybackListScreenState();
}

class _PlaybackListScreenState extends State<PlaybackListScreen> {
  List<File> _videos = [];
  bool _loading = true;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loadVideos();
  }

  Future<void> _loadVideos() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }

    try {
      final directories = await getShyamRecordingDirectories();
      final Map<String, File> found = {};

      for (final dir in directories) {
        if (!await dir.exists()) continue;

        await for (final entity in dir.list()) {
          if (entity is! File) continue;
          if (!entity.path.toLowerCase().endsWith('.mp4')) continue;

          try {
            if (await entity.length() > 0) {
              found[entity.path] = entity;
            }
          } catch (_) {}
        }
      }

      final videos = found.values.toList();

      videos.sort((a, b) {
        return b.lastModifiedSync().compareTo(a.lastModifiedSync());
      });

      if (!mounted) return;

      setState(() {
        _videos = videos;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _videos = [];
        _loading = false;
        _loadError = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Playback Recordings'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadVideos,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _videos.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _loadError == null
                          ? 'No recordings found. Record a clip, press Stop & Save, then tap Refresh.'
                          : 'Could not read recordings: $_loadError',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: _videos.length,
                  itemBuilder: (context, index) {
                    final file = _videos[index];
                    final name = file.uri.pathSegments.last;

                    final sizeMb =
                        (file.lengthSync() / (1024 * 1024))
                            .toStringAsFixed(1);

                    return ListTile(
                      leading: const Icon(
                        Icons.play_circle_fill,
                        color: Colors.amber,
                      ),
                      title: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text('$sizeMb MB'),
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) =>
                                VideoPlayerScreen(file: file),
                          ),
                        );
                      },
                    );
                  },
                ),
    );
  }
}

class VideoPlayerScreen extends StatefulWidget {
  final File file;

  const VideoPlayerScreen({
    super.key,
    required this.file,
  });

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  late final VideoPlayerController _controller;
  bool _ready = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _initializeVideo();
  }

  Future<void> _initializeVideo() async {
    _controller = VideoPlayerController.file(widget.file);

    try {
      await _controller.initialize();

      if (!mounted) return;

      setState(() {
        _ready = true;
      });

      await _controller.play();
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _error = e.toString();
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.file.uri.pathSegments.last),
      ),
      body: Center(
        child: _error != null
            ? Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  'Video open error: $_error',
                  textAlign: TextAlign.center,
                ),
              )
            : _ready
                ? AspectRatio(
                    aspectRatio: _controller.value.aspectRatio,
                    child: VideoPlayer(_controller),
                  )
                : const CircularProgressIndicator(),
      ),
      floatingActionButton: _ready
          ? FloatingActionButton(
              onPressed: () {
                if (_controller.value.isPlaying) {
                  _controller.pause();
                } else {
                  _controller.play();
                }
                setState(() {});
              },
              child: Icon(
                _controller.value.isPlaying
                    ? Icons.pause
                    : Icons.play_arrow,
              ),
            )
          : null,
    );
  }
}
