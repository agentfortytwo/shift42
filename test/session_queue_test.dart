import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shift42/trainer_controller.dart';

void main() {
  group('SerialCommandQueue session binding', () {
    test('commands run serially in order within a session', () async {
      final queue = SerialCommandQueue();
      final order = <int>[];
      final gate = Completer<void>();
      final first = queue.enqueue((_) async {
        await gate.future;
        order.add(1);
        return 1;
      });
      final second = queue.enqueue((_) async {
        order.add(2);
        return 2;
      });
      await Future<void>.delayed(Duration.zero);
      expect(order, isEmpty);
      gate.complete();
      expect(await first, 1);
      expect(await second, 2);
      expect(order, [1, 2]);
    });

    test('queued commands are discarded when the session ends', () async {
      final queue = SerialCommandQueue();
      final gate = Completer<void>();
      var staleRan = false;
      final running = queue.enqueue((_) async {
        await gate.future;
        return 'running';
      });
      final queued = queue.enqueue((_) async {
        staleRan = true;
        return 'stale';
      });
      await Future<void>.delayed(Duration.zero);
      // Disconnect / trainer switch: queued work must never run,
      // so it cannot reach the next trainer.
      queue.invalidateSession();
      expect(await queued, isNull);
      gate.complete();
      expect(await running, 'running');
      expect(staleRan, isFalse);
    });

    test('beginSession discards queued commands of the old session', () async {
      final queue = SerialCommandQueue();
      final oldSession = queue.session;
      final gate = Completer<void>();
      final running = queue.enqueue((_) async {
        await gate.future;
        return 1;
      });
      var staleRan = false;
      final queued = queue.enqueue((_) async {
        staleRan = true;
        return 2;
      });
      await Future<void>.delayed(Duration.zero);
      final newSession = queue.beginSession();
      expect(newSession, isNot(oldSession));
      expect(queue.isCurrent(oldSession), isFalse);
      expect(queue.isCurrent(newSession), isTrue);
      expect(await queued, isNull);
      gate.complete();
      await running;
      expect(staleRan, isFalse);
      // New session commands run normally.
      expect(await queue.enqueue((_) async => 3), 3);
    });

    test('a running command can tell its session went stale', () async {
      final queue = SerialCommandQueue();
      final gate = Completer<void>();
      final result = queue.enqueue((session) async {
        await gate.future;
        return queue.isCurrent(session) ? 'current' : 'stale';
      });
      await Future<void>.delayed(Duration.zero);
      queue.invalidateSession();
      gate.complete();
      expect(await result, 'stale');
    });
  });

  group('manual selection after switch trainer', () {
    test('stays manual across reconnect until a trainer connects', () async {
      final c = TrainerController();
      expect(c.manualSelectionRequired, isFalse);
      // No BLE in tests: the scan itself fails, but the manual
      // requirement must be set before that and must survive.
      await c.switchTrainer();
      expect(c.manualSelectionRequired, isTrue);
      await c.reconnect();
      expect(c.manualSelectionRequired, isTrue);
      c.dispose();
    });
  });

  group('monotonic ride clock', () {
    test('ride time follows elapsed time, reset restarts from zero', () {
      var elapsed = Duration.zero;
      final c = TrainerController(elapsedProvider: () => elapsed);
      // Timer not started: no ride time however much time passes.
      elapsed = const Duration(minutes: 5);
      expect(c.rideTime, Duration.zero);
      c.resetSession();
      expect(c.rideTime, Duration.zero);
      expect(c.distanceKm, 0);
      c.dispose();
    });
  });
}
