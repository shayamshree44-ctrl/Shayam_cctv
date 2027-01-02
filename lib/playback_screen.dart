import 'dart:async';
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
  List<File> _videos = <File>[];
  final Map<String, ({int size, DateTime modified})> _videoStats = {};
  bool _loading = true;
  String? _error;
  String _folderPath = '';

  @override
  void initState() {
    super.initState();
    _loadVideos();
  }

  Future<void> _loadVideos() async {
    if (!mounted) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      // Recordings can be left in the app's fallback folders when Android
      // blocks writing to the public Movies directory. Search every known
      // recording location instead of checking only the public folder.
      final directories = await getShyamRecordingDirectories();
      final dated = <({File file, DateTime modified, int size})>[];
      final seenPaths = <String>{};
      final unreadableDirectories = <String>[];

      for (final directory in directories) {
        try {
          if (!await directory.exists()) continue;

          await for (final entity in directory.list(followLinks: false)) {
            if (entity is! File ||
                !entity.path.toLowerCase().endsWith('.mp4') ||
                !seenPaths.add(entity.path)) {
              continue;
            }

            try {
              final stat = await entity.stat();
              if (stat.size > 0) {
                dated.add((
                  file: entity,
                  modified: stat.modified,
                  size: stat.size,
                ));
              }
            } catch (_) {}
          }
        } catch (_) {
          unreadableDirectories.add(directory.path);
        }
      }

      dated.sort((a, b) => b.modified.compareTo(a.modified));

      if (!mounted) return;

      setState(() {
        _videos = dated.map((item) => item.file).toList();
        _videoStats
          ..clear()
          ..addEntries(
            dated.map(
              (item) => MapEntry(
                item.file.path,
                (size: item.size, modified: item.modified),
              ),
            ),
          );
        _folderPath = directories.map((dir) => dir.path).join('\n');
        _error = dated.isEmpty && directories.isNotEmpty &&
                unreadableDirectories.length == directories.length
            ? 'Recording folders could not be read. Check app storage permission.'
            : null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _videos = <File>[];
        _videoStats.clear();
        _folderPath = '';
        _error = error.toString();
        _loading = false;
      });
    }
  }

  String _formatSize(int bytes) {
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }

    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Playback Recordings'),
        actions: [
          IconButton(
            tooltip: 'Refresh recordings',
            onPressed: _loading ? null : _loadVideos,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(),
            )
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.folder_off, size: 48),
                        const SizedBox(height: 12),
                        const Text(
                          'Recording folder open nahi ho paya.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 8),
                        SelectableText(
                          _error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 12),
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton.icon(
                          onPressed: _loadVideos,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Try again'),
                        ),
                      ],
                    ),
                  ),
                )
              : _videos.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.video_library_outlined,
                              size: 52,
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              'Abhi koi saved recording nahi mili.',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Recording stop/save hone ke baad Refresh dabayein.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Colors.white70,
                              ),
                            ),
                            if (_folderPath.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              SelectableText(
                                _folderPath,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 11),
                              ),
                            ],
                            const SizedBox(height: 12),
                            ElevatedButton.icon(
                              onPressed: _loadVideos,
                              icon: const Icon(Icons.refresh),
                              label: const Text('Refresh'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _loadVideos,
                      child: ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemCount: _videos.length,
                        itemBuilder: (context, index) {
                          final file = _videos[index];

                          final name = file.uri.pathSegments.isEmpty
                              ? file.path
                              : file.uri.pathSegments.last;

                          final stat = _videoStats[file.path];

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
                            subtitle: Text(
                              stat == null
                                  ? file.path
                                  : '${_formatSize(stat.size)}  •  ${stat.modified}',
                            ),
                            onTap: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => VideoPlayerScreen(
                                    file: file,
                                  ),
                                ),
                              );
                            },
                          );
                        },
                      ),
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
  bool _failed = false;
  String? _error;

  @override
  void initState() {
    super.initState();

    _controller = VideoPlayerController.file(widget.file);
    _initializePlayer();
  }

  Future<void> _initializePlayer() async {
    try {
      await _controller.initialize();

      if (!mounted) return;

      setState(() {
        _ready = true;
      });

      await _controller.play();
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _failed = true;
        _error = error.toString();
      });
    }
  }

  @override
  void dispose() {
    unawaited(
      _controller.dispose().catchError((_) {}),
    );

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.file.uri.pathSegments.isEmpty
              ? 'Recording'
              : widget.file.uri.pathSegments.last,
        ),
      ),
      body: Center(
        child: _failed
            ? Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  'Video play nahi ho paya.\n$_error',
                  textAlign: TextAlign.center,
                ),
              )
            : !_ready
                ? const CircularProgressIndicator()
                : AspectRatio(
                    aspectRatio: _controller.value.aspectRatio > 0
                        ? _controller.value.aspectRatio
                        : 16 / 9,
                    child: VideoPlayer(_controller),
                  ),
      ),
      floatingActionButton: _ready
          ? FloatingActionButton(
              onPressed: () async {
                if (_controller.value.isPlaying) {
                  await _controller.pause();
                } else {
                  await _controller.play();
                }

                if (mounted) {
                  setState(() {});
                }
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
