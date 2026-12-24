import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/error/error_reporter.dart';

void main() {
  late List<List<Map<String, Object>>> sent;
  late ErrorReporter reporter;

  setUp(() {
    sent = [];
    reporter = ErrorReporter(delay: Duration.zero)
      ..route = (() => '/library')
      ..send = (errors) async {
        sent.add(errors);
        return true;
      };
  });

  test('the same error is sent once with a count, inside the server limits', () async {
    final stack = StackTrace.current;
    for (var i = 0; i < 3; i++) {
      reporter.record('rendering library', StateError('x' * 5000), stack);
    }
    await reporter.flush();
    final error = sent.single.single;
    expect(error['count'], 3);
    expect(error['type'], 'StateError');
    expect(error['route'], '/library');
    expect((error['message']! as String).length, 1000);
    expect((error['stack']! as String).length, lessThanOrEqualTo(4000));
    expect((error['reference']! as String).length, 8);
  });

  test('a network failure is routine, unless a widget threw it', () async {
    reporter.record('async', const SocketException('down'), null);
    reporter.record('image resource service', TimeoutException('slow'), null);
    await reporter.flush();
    expect(sent, isEmpty);
    reporter.record('widgets library', const SocketException('down'), null);
    await reporter.flush();
    expect(sent.single.single['type'], 'SocketException');
  });

  test('a batch that did not go out is kept, and no more than twenty wait', () async {
    reporter.send = (_) async => throw const SocketException('offline');
    for (var i = 0; i < 30; i++) {
      reporter.record('async', StateError('$i'), null);
    }
    await reporter.flush();
    reporter.send = (errors) async {
      sent.add(errors);
      return true;
    };
    await reporter.flush();
    expect(sent.single, hasLength(20));
    await reporter.flush();
    expect(sent, hasLength(1));
  });

  test('installing keeps the handlers that were there', () async {
    final previous = FlutterError.onError;
    final previousAsync = PlatformDispatcher.instance.onError;
    final seen = <Object>[];
    FlutterError.onError = (d) => seen.add(d.exception);
    installErrorReporting();
    final error = StateError('kept');
    FlutterError.onError!(FlutterErrorDetails(exception: error, library: 'rendering library'));
    expect(PlatformDispatcher.instance.onError!(error, StackTrace.empty), isTrue);
    FlutterError.onError = previous;
    PlatformDispatcher.instance.onError = previousAsync;
    expect(seen, [error]);
    appErrorReporter.send = (errors) async {
      sent.add(errors);
      return true;
    };
    await appErrorReporter.flush();
    appErrorReporter.send = null;
    expect(sent.single.map((e) => e['source']), ['rendering library']);
    expect(sent.single.single['count'], 2);
  });
}
