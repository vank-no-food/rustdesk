import 'package:flutter_hbb/linkdesk/auto_virtual_display.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('isAutoVirtualDisplayEnabled', () {
    test('defaults to enabled unless explicitly set to N', () {
      expect(isAutoVirtualDisplayEnabled(null), isTrue);
      expect(isAutoVirtualDisplayEnabled(''), isTrue);
      expect(isAutoVirtualDisplayEnabled('Y'), isTrue);
      expect(isAutoVirtualDisplayEnabled('N'), isFalse);
    });
  });

  group('computeAdaptiveVirtualResolution', () {
    test('clamps bounds and enforces even dimensions', () {
      expect(
        computeAdaptiveVirtualResolution(1920, 1080),
        (width: 1920, height: 1080),
      );
      expect(
        computeAdaptiveVirtualResolution(1513, 983),
        (width: 1512, height: 982),
      );
      expect(
        computeAdaptiveVirtualResolution(800, 500),
        (width: 1024, height: 600),
      );
      expect(
        computeAdaptiveVirtualResolution(5120, 2880),
        (width: 3840, height: 2160),
      );
      expect(computeAdaptiveVirtualResolution(0, 1080), isNull);
    });
  });

  group('AutoVirtualDisplayTracker', () {
    test('creates slot 1 on macOS/slot-based VDD, switches on arrival, cleans up on close', () {
      final tracker = AutoVirtualDisplayTracker();

      final action = tracker.onPeerInfoReady(
        enabled: true,
        isDefaultConn: true,
        hasKeyboard: true,
        viewOnly: false,
        isSlotBasedVdd: true,
        isAmyuniVdd: false,
        privacyBlocksVirtualDisplay: false,
        activeSlots: const [],
        displayIsVirtual: const [false],
        currentDisplay: 0,
      );
      expect(action.type, AutoVirtualDisplayActionType.createSlot);
      expect(action.slot, 1);
      expect(tracker.autoCreatedSlot, 1);

      // New virtual display arrives at index 1
      final target = tracker.onDisplaysUpdated(
        displayIsVirtual: const [false, true],
        currentDisplay: 0,
      );
      expect(target, 1);

      // Subsequent display updates do not re-switch
      expect(
        tracker.onDisplaysUpdated(
          displayIsVirtual: const [false, true],
          currentDisplay: 0,
        ),
        isNull,
      );

      // Cleanup returns slot 1 once
      expect(tracker.takeSlotToCleanupOnClose(), 1);
      expect(tracker.takeSlotToCleanupOnClose(), isNull);
    });

    test('uses index 0 for Amyuni IDD and falls back to newly appended display index', () {
      final tracker = AutoVirtualDisplayTracker();

      final action = tracker.onPeerInfoReady(
        enabled: true,
        isDefaultConn: true,
        hasKeyboard: true,
        viewOnly: false,
        isSlotBasedVdd: false,
        isAmyuniVdd: true,
        privacyBlocksVirtualDisplay: false,
        activeSlots: const [],
        displayIsVirtual: const [false],
        currentDisplay: 0,
      );
      expect(action.type, AutoVirtualDisplayActionType.createSlot);
      expect(action.slot, 0);

      // Amyuni display may not report 0x0 original resolution
      final target = tracker.onDisplaysUpdated(
        displayIsVirtual: const [false, false],
        currentDisplay: 0,
      );
      expect(target, 1);
      expect(tracker.takeSlotToCleanupOnClose(), 0);
    });

    test('switches to existing virtual display without creating a duplicate or unplugging it', () {
      final tracker = AutoVirtualDisplayTracker();

      final action = tracker.onPeerInfoReady(
        enabled: true,
        isDefaultConn: true,
        hasKeyboard: true,
        viewOnly: false,
        isSlotBasedVdd: true,
        isAmyuniVdd: false,
        privacyBlocksVirtualDisplay: false,
        activeSlots: const [1],
        displayIsVirtual: const [false, true],
        currentDisplay: 0,
      );
      expect(action.type, AutoVirtualDisplayActionType.switchToDisplay);
      expect(action.displayIndex, 1);
      expect(tracker.takeSlotToCleanupOnClose(), isNull);
    });

    test('does nothing when disabled, view-only, or blocked by Windows privacy mode', () {
      final disabledTracker = AutoVirtualDisplayTracker();
      expect(
        disabledTracker
            .onPeerInfoReady(
              enabled: false,
              isDefaultConn: true,
              hasKeyboard: true,
              viewOnly: false,
              isSlotBasedVdd: true,
              isAmyuniVdd: false,
              privacyBlocksVirtualDisplay: false,
              activeSlots: const [],
              displayIsVirtual: const [false],
              currentDisplay: 0,
            )
            .type,
        AutoVirtualDisplayActionType.none,
      );

      final privacyTracker = AutoVirtualDisplayTracker();
      expect(
        privacyTracker
            .onPeerInfoReady(
              enabled: true,
              isDefaultConn: true,
              hasKeyboard: true,
              viewOnly: false,
              isSlotBasedVdd: false,
              isAmyuniVdd: true,
              privacyBlocksVirtualDisplay: true,
              activeSlots: const [],
              displayIsVirtual: const [false],
              currentDisplay: 0,
            )
            .type,
        AutoVirtualDisplayActionType.none,
      );
    });
  });
}
