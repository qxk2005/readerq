library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'package:ffi/ffi.dart';

typedef _RqInitC = Pointer<Utf8> Function(Pointer<Utf8> dbPath);
typedef _RqInitDart = Pointer<Utf8> Function(Pointer<Utf8> dbPath);

typedef _RqInvokeSyncC = Pointer<Utf8> Function(
    Pointer<Utf8> method, Pointer<Utf8> payload);
typedef _RqInvokeSyncDart = Pointer<Utf8> Function(
    Pointer<Utf8> method, Pointer<Utf8> payload);

typedef _RqAsyncCallbackC = Void Function(
    Int64 requestId, Int32 isDone, Pointer<Utf8> payloadJson);

typedef _RqInvokeAsyncC = Void Function(
    Int64 requestId,
    Pointer<Utf8> method,
    Pointer<Utf8> payload,
    Pointer<NativeFunction<_RqAsyncCallbackC>> callback);
typedef _RqInvokeAsyncDart = void Function(
    int requestId,
    Pointer<Utf8> method,
    Pointer<Utf8> payload,
    Pointer<NativeFunction<_RqAsyncCallbackC>> callback);

typedef _RqCancelTaskC = Void Function(Int64 requestId);
typedef _RqCancelTaskDart = void Function(int requestId);

typedef _RqFreeStringC = Void Function(Pointer<Utf8> ptr);
typedef _RqFreeStringDart = void Function(Pointer<Utf8> ptr);

String? _customDylibPath;

DynamicLibrary _loadNativeLibrary([String? explicitPath]) {
  if (explicitPath != null && explicitPath.isNotEmpty) {
    return DynamicLibrary.open(explicitPath);
  }
  if (_customDylibPath != null && _customDylibPath!.isNotEmpty) {
    return DynamicLibrary.open(_customDylibPath!);
  }
  final envLib = Platform.environment['READERQ_CORE_LIB'];
  if (envLib != null && envLib.isNotEmpty && File(envLib).existsSync()) {
    return DynamicLibrary.open(envLib);
  }
  if (Platform.isIOS || Platform.isMacOS) {
    // In Flutter macOS/iOS app bundles, symbols are force-loaded into the process
    // or inside readerq_ffi.framework. During headless `flutter test`, load built dylib.
    try {
      final proc = DynamicLibrary.process();
      proc.lookup('rq_init');
      return proc;
    } catch (_) {}
    try {
      final fw = DynamicLibrary.open('readerq_ffi.framework/readerq_ffi');
      fw.lookup('rq_init');
      return fw;
    } catch (_) {}
    final subPaths = [
      'rust/target/aarch64-apple-darwin/release/libreaderq_core.dylib',
      'rust/target/x86_64-apple-darwin/release/libreaderq_core.dylib',
      'rust/target/release/libreaderq_core.dylib',
      'flutter_app/rust/target/aarch64-apple-darwin/release/libreaderq_core.dylib',
      'flutter_app/rust/target/x86_64-apple-darwin/release/libreaderq_core.dylib',
    ];
    final loadErrors = <String>[];
    Directory dir = Directory.current.absolute;
    for (var depth = 0; depth < 5; depth++) {
      for (final rel in subPaths) {
        final f = rel.startsWith('/') ? File(rel) : File('${dir.path}/$rel');
        if (f.existsSync()) {
          try {
            final lib = DynamicLibrary.open(f.path);
            lib.lookup('rq_init');
            return lib;
          } catch (e) {
            loadErrors.add('${f.path}: $e');
          }
        }
      }
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    if (loadErrors.isNotEmpty) {
      throw ArgumentError(
        'Failed to load libreaderq_core.dylib (cwd=${Directory.current.path}): ${loadErrors.join(" | ")}',
      );
    }
    return DynamicLibrary.process();
  }
  if (Platform.isAndroid) {
    return DynamicLibrary.open('libreaderq_core.so');
  }
  if (Platform.isWindows) {
    return DynamicLibrary.open('readerq_core.dll');
  }
  return DynamicLibrary.open('libreaderq_core.so');
}

class _Bindings {
  final String? explicitPath;
  _Bindings([this.explicitPath]);

  late final DynamicLibrary lib = _loadNativeLibrary(explicitPath);
  late final _RqInitDart rqInit =
      lib.lookupFunction<_RqInitC, _RqInitDart>('rq_init');
  late final _RqInvokeSyncDart rqInvokeSync =
      lib.lookupFunction<_RqInvokeSyncC, _RqInvokeSyncDart>('rq_invoke_sync');
  late final _RqInvokeAsyncDart rqInvokeAsync =
      lib.lookupFunction<_RqInvokeAsyncC, _RqInvokeAsyncDart>(
          'rq_invoke_async');
  late final _RqCancelTaskDart rqCancelTask =
      lib.lookupFunction<_RqCancelTaskC, _RqCancelTaskDart>('rq_cancel_task');
  late final _RqFreeStringDart rqFreeString =
      lib.lookupFunction<_RqFreeStringC, _RqFreeStringDart>('rq_free_string');

  String readAndFree(Pointer<Utf8> ptr) {
    if (ptr == nullptr) return '{"ok":false,"error":"null pointer"}';
    try {
      return ptr.toDartString();
    } finally {
      rqFreeString(ptr);
    }
  }
}

class ReaderQCoreException implements Exception {
  final String message;
  const ReaderQCoreException(this.message);
  @override
  String toString() => message;
}

class _WorkerRequest {
  final int id;
  final String? initDbPath;
  final String? dylibPath;
  final String method;
  final String payloadJson;
  const _WorkerRequest({
    required this.id,
    this.initDbPath,
    this.dylibPath,
    required this.method,
    required this.payloadJson,
  });
}

class _WorkerResponse {
  final int id;
  final String rawJson;
  const _WorkerResponse(this.id, this.rawJson);
}

void _workerIsolateMain(SendPort mainSendPort) {
  final port = ReceivePort();
  mainSendPort.send(port.sendPort);
  _Bindings? bindings;

  port.listen((msg) {
    if (msg is _WorkerRequest) {
      try {
        bindings ??= _Bindings(msg.dylibPath);
        if (msg.initDbPath != null) {
          final pPtr = msg.initDbPath!.toNativeUtf8();
          try {
            final res = bindings!.readAndFree(bindings!.rqInit(pPtr));
            mainSendPort.send(_WorkerResponse(msg.id, res));
          } finally {
            malloc.free(pPtr);
          }
          return;
        }
        final mPtr = msg.method.toNativeUtf8();
        final jPtr = msg.payloadJson.toNativeUtf8();
        try {
          final res = bindings!.readAndFree(bindings!.rqInvokeSync(mPtr, jPtr));
          mainSendPort.send(_WorkerResponse(msg.id, res));
        } finally {
          malloc.free(mPtr);
          malloc.free(jPtr);
        }
      } catch (e) {
        mainSendPort.send(
          _WorkerResponse(
            msg.id,
            jsonEncode({'ok': false, 'error': e.toString()}),
          ),
        );
      }
    }
  });
}

/// High-performance non-blocking bridge to `readerq_core` (Rust).
/// - All SQLite/FTS5/AST queries execute on a dedicated persistent Worker Isolate (zero UI jank at 120Hz).
/// - Streaming tasks (100k Readwise sync, AI SSE streaming, OSS vault) run on Rust's Tokio runtime
///   and push incremental events back via `NativeCallable.listener`.
class ReaderQCoreBridge {
  ReaderQCoreBridge._();
  static final ReaderQCoreBridge instance = ReaderQCoreBridge._();

  late final _Bindings _mainBindings = _Bindings(_customDylibPath);
  SendPort? _workerSendPort;
  final Map<int, Completer<String>> _pendingSync = {};
  final Map<int, StreamController<Map<String, dynamic>>> _activeStreams = {};
  final Map<int, Completer<dynamic>> _asyncCompleters = {};
  NativeCallable<_RqAsyncCallbackC>? _nativeCallback;
  int _nextId = 1;
  bool _initialized = false;

  bool get isInitialized => _initialized;

  Future<Map<String, dynamic>> init(String dbPath, {String? dylibPath}) async {
    if (dylibPath != null) {
      _customDylibPath = dylibPath;
    }
    if (_workerSendPort == null) {
      final ready = Completer<SendPort>();
      final recv = ReceivePort();
      recv.listen((msg) {
        if (msg is SendPort && !ready.isCompleted) {
          ready.complete(msg);
        } else if (msg is _WorkerResponse) {
          _pendingSync.remove(msg.id)?.complete(msg.rawJson);
        }
      });
      await Isolate.spawn(_workerIsolateMain, recv.sendPort,
          debugName: 'ReaderQRustWorker');
      _workerSendPort = await ready.future;
    }

    _nativeCallback ??=
        NativeCallable<_RqAsyncCallbackC>.listener(_handleAsyncNativeEvent)
          ..keepIsolateAlive = false;

    final id = _nextId++;
    final completer = Completer<String>();
    _pendingSync[id] = completer;
    _workerSendPort!.send(_WorkerRequest(
      id: id,
      initDbPath: dbPath,
      dylibPath: dylibPath,
      method: 'init',
      payloadJson: '{}',
    ));
    final raw = await completer.future;
    final decoded = _unwrapEnvelope(raw) as Map<String, dynamic>;
    _initialized = true;
    return decoded;
  }

  void _handleAsyncNativeEvent(
      int requestId, int isDone, Pointer<Utf8> payloadPtr) {
    final jsonStr = _mainBindings.readAndFree(payloadPtr);
    if (isDone == 0) {
      final ctrl = _activeStreams[requestId];
      if (ctrl != null && !ctrl.isClosed) {
        try {
          final map = jsonDecode(jsonStr) as Map<String, dynamic>;
          ctrl.add(map);
        } catch (_) {}
      }
    } else {
      final ctrl = _activeStreams.remove(requestId);
      final comp = _asyncCompleters.remove(requestId);
      try {
        final data = _unwrapEnvelope(jsonStr);
        comp?.complete(data);
      } catch (e) {
        ctrl?.addError(e);
        comp?.completeError(e);
      } finally {
        ctrl?.close();
      }
    }
  }

  dynamic _unwrapEnvelope(String rawJson) {
    final map = jsonDecode(rawJson) as Map<String, dynamic>;
    if (map['ok'] == true) {
      return map['data'];
    }
    throw ReaderQCoreException(
        (map['error'] ?? 'Unknown Rust core error').toString());
  }

  /// Execute fast SQLite / FTS5 / AST command on background Worker Isolate.
  Future<dynamic> call(String method, [Map<String, dynamic>? payload]) async {
    final port = _workerSendPort;
    if (port == null) {
      throw const ReaderQCoreException('ReaderQCoreBridge not initialized');
    }
    final id = _nextId++;
    final completer = Completer<String>();
    _pendingSync[id] = completer;
    port.send(_WorkerRequest(
      id: id,
      method: method,
      payloadJson: payload == null ? '{}' : jsonEncode(payload),
    ));
    final raw = await completer.future;
    return _unwrapEnvelope(raw);
  }

  /// Execute long-running / streaming Rust Tokio task with cancellation & progress events.
  ({
    int taskId,
    Stream<Map<String, dynamic>> events,
    Future<dynamic> result,
    void Function() cancel,
  }) invokeStream(String method, [Map<String, dynamic>? payload]) {
    final reqId = _nextId++;
    final ctrl = StreamController<Map<String, dynamic>>.broadcast();
    final comp = Completer<dynamic>();
    _activeStreams[reqId] = ctrl;
    _asyncCompleters[reqId] = comp;

    final mPtr = method.toNativeUtf8();
    final pPtr = (payload == null ? '{}' : jsonEncode(payload)).toNativeUtf8();
    try {
      _mainBindings.rqInvokeAsync(
          reqId, mPtr, pPtr, _nativeCallback!.nativeFunction);
    } finally {
      malloc.free(mPtr);
      malloc.free(pPtr);
    }

    return (
      taskId: reqId,
      events: ctrl.stream,
      result: comp.future,
      cancel: () => _mainBindings.rqCancelTask(reqId),
    );
  }

  void cancelTask(int taskId) {
    _mainBindings.rqCancelTask(taskId);
  }
}
