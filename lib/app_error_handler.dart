import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:ui';

class AppError {
  final String title;
  final String message;
  final String details;
  final DateTime time;

  AppError({
    required this.title,
    required this.message,
    required this.details,
  }) : time = DateTime.now();
}

class AppErrorHandler {
  static final ValueNotifier<AppError?> current =
      ValueNotifier<AppError?>(null);

  static void install() {
    FlutterError.onError = (FlutterErrorDetails details) {
      FlutterError.presentError(details);

      report(
        'Flutter UI Error',
        details.exceptionAsString(),
        details.stack?.toString() ?? 'Stack trace unavailable',
      );
    };

    PlatformDispatcher.instance.onError =
        (Object error, StackTrace stack) {
      report(
        'Platform Error',
        error.toString(),
        stack.toString(),
      );
      return true;
    };
  }

  static void report(
    String title,
    String message,
    String details,
  ) {
    current.value = AppError(
      title: title,
      message: message,
      details: details,
    );
  }

  static void clear() {
    current.value = null;
  }
}

class AppErrorOverlay extends StatelessWidget {
  final Widget child;

  const AppErrorOverlay({
    super.key,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        child,
        ValueListenableBuilder<AppError?>(
          valueListenable: AppErrorHandler.current,
          builder: (context, error, _) {
            if (error == null) {
              return const SizedBox.shrink();
            }

            return Positioned.fill(
              child: Material(
                color: Colors.black87,
                child: SafeArea(
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Card(
                        color: const Color(0xFF252525),
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment:
                                CrossAxisAlignment.stretch,
                            children: [
                              const Icon(
                                Icons.error_outline,
                                color: Colors.redAccent,
                                size: 55,
                              ),
                              const SizedBox(height: 12),
                              const Text(
                                'SHYAM CCTV में समस्या आई',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 18),
                              Text(
                                'Error: ${error.title}',
                                style: const TextStyle(
                                  color: Colors.orangeAccent,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(error.message),
                              const SizedBox(height: 12),
                              Text(
                                'समय: ${error.time}',
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(height: 16),
                              ExpansionTile(
                                title: const Text(
                                  'Technical Error Details',
                                  style: TextStyle(color: Colors.white),
                                ),
                                children: [
                                  SelectableText(
                                    error.details,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: Colors.white70,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              ElevatedButton.icon(
                                onPressed: () {
                                  Clipboard.setData(
                                    ClipboardData(
                                      text:
                                          '${error.title}\n'
                                          '${error.message}\n'
                                          '${error.details}',
                                    ),
                                  );
                                  ScaffoldMessenger.of(context)
                                      .showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Error details copied',
                                      ),
                                    ),
                                  );
                                },
                                icon: const Icon(Icons.copy),
                                label: const Text('COPY ERROR DETAILS'),
                              ),
                              TextButton(
                                onPressed: AppErrorHandler.clear,
                                child: const Text('CLOSE'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
