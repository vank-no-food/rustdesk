import 'session_display_controls.dart';

/// Standard resolutions offered as quick presets on virtual displays.
const List<({int width, int height})> kVirtualDisplayQuickResolutions = [
  (width: 1920, height: 1080),
  (width: 2560, height: 1440),
  (width: 2560, height: 1600),
  (width: 1440, height: 900),
  (width: 1280, height: 720),
];

/// Auto-virtual-display is enabled by default unless explicitly set to `'N'`.
bool isAutoVirtualDisplayEnabled(String? optionValue) {
  return optionValue != 'N';
}

/// Clamps a local logical monitor size into a safe, even-dimension virtual
/// display resolution suitable for hardware video encoders.
({int width, int height})? computeAdaptiveVirtualResolution(
    int localWidth, int localHeight) {
  if (localWidth <= 0 || localHeight <= 0) return null;
  var w = localWidth.clamp(1024, 3840);
  var h = localHeight.clamp(600, 2160);
  w = w & ~1;
  h = h & ~1;
  if (w < 640 || h < 480) return null;
  return (width: w, height: h);
}

enum AutoVirtualDisplayActionType {
  none,
  createSlot,
  switchToDisplay,
}

class AutoVirtualDisplayAction {
  const AutoVirtualDisplayAction.none()
      : type = AutoVirtualDisplayActionType.none,
        slot = null,
        displayIndex = null;

  const AutoVirtualDisplayAction.createSlot(int this.slot)
      : type = AutoVirtualDisplayActionType.createSlot,
        displayIndex = null;

  const AutoVirtualDisplayAction.switchToDisplay(int this.displayIndex)
      : type = AutoVirtualDisplayActionType.switchToDisplay,
        slot = null;

  final AutoVirtualDisplayActionType type;
  final int? slot;
  final int? displayIndex;
}

/// Per-session state machine for automatic virtual display creation,
/// auto-switching to the newly added display, and cleanup on disconnect.
class AutoVirtualDisplayTracker {
  bool _handledInitialPeerInfo = false;
  bool _waitingForCreatedDisplay = false;
  bool _switchedToVirtual = false;
  int? _autoCreatedSlot;
  int _initialDisplayCount = 0;
  Set<int> _initialVirtualIndices = <int>{};

  int? get autoCreatedSlot => _autoCreatedSlot;
  bool get isWaitingForCreatedDisplay => _waitingForCreatedDisplay;

  void reset() {
    _handledInitialPeerInfo = false;
    _waitingForCreatedDisplay = false;
    _switchedToVirtual = false;
    _autoCreatedSlot = null;
    _initialDisplayCount = 0;
    _initialVirtualIndices = <int>{};
  }

  /// Decides what action (if any) to perform once initial PeerInfo arrives.
  AutoVirtualDisplayAction onPeerInfoReady({
    required bool enabled,
    required bool isDefaultConn,
    required bool hasKeyboard,
    required bool viewOnly,
    required bool isSlotBasedVdd,
    required bool isAmyuniVdd,
    required bool privacyBlocksVirtualDisplay,
    required List<int> activeSlots,
    required List<bool> displayIsVirtual,
    required int currentDisplay,
    int maxVirtualDisplays = 4,
  }) {
    if (_handledInitialPeerInfo) {
      return const AutoVirtualDisplayAction.none();
    }
    if (!enabled ||
        !isDefaultConn ||
        !hasKeyboard ||
        viewOnly ||
        privacyBlocksVirtualDisplay ||
        (!isSlotBasedVdd && !isAmyuniVdd)) {
      return const AutoVirtualDisplayAction.none();
    }

    _handledInitialPeerInfo = true;
    _initialDisplayCount = displayIsVirtual.length;
    _initialVirtualIndices = <int>{
      for (var i = 0; i < displayIsVirtual.length; i++)
        if (displayIsVirtual[i]) i,
    };

    // If a virtual display already exists on the peer (e.g. headless fallback
    // or user-created display), switch to it instead of stacking another one.
    if (_initialVirtualIndices.isNotEmpty) {
      final target = _initialVirtualIndices.first;
      _switchedToVirtual = true;
      if (currentDisplay == target) {
        return const AutoVirtualDisplayAction.none();
      }
      return AutoVirtualDisplayAction.switchToDisplay(target);
    }

    if (isSlotBasedVdd) {
      final slot = nextAvailableVirtualDisplaySlot(
        activeSlots,
        maxCount: maxVirtualDisplays,
      );
      if (slot == null) {
        return const AutoVirtualDisplayAction.none();
      }
      _autoCreatedSlot = slot;
      _waitingForCreatedDisplay = true;
      return AutoVirtualDisplayAction.createSlot(slot);
    }

    // Amyuni IDD uses index 0 for plug-in/plug-out one display.
    _autoCreatedSlot = 0;
    _waitingForCreatedDisplay = true;
    return const AutoVirtualDisplayAction.createSlot(0);
  }

  /// Called whenever the peer's display list updates. Returns the display index
  /// to switch to when our newly created virtual display appears.
  int? onDisplaysUpdated({
    required List<bool> displayIsVirtual,
    required int currentDisplay,
  }) {
    if (!_waitingForCreatedDisplay || _switchedToVirtual) {
      return null;
    }

    // Prefer a newly appeared display explicitly flagged as virtual.
    for (var i = 0; i < displayIsVirtual.length; i++) {
      if (displayIsVirtual[i] && !_initialVirtualIndices.contains(i)) {
        _waitingForCreatedDisplay = false;
        _switchedToVirtual = true;
        return currentDisplay == i ? null : i;
      }
    }

    // Fallback for drivers (e.g. Amyuni) where original_resolution may not be 0x0.
    if (displayIsVirtual.length > _initialDisplayCount) {
      final target = displayIsVirtual.length - 1;
      _waitingForCreatedDisplay = false;
      _switchedToVirtual = true;
      return currentDisplay == target ? null : target;
    }

    return null;
  }

  /// Returns the auto-created slot (if any) to unplug on session disconnect,
  /// and clears internal state so cleanup is idempotent.
  int? takeSlotToCleanupOnClose() {
    final slot = _autoCreatedSlot;
    _autoCreatedSlot = null;
    _waitingForCreatedDisplay = false;
    return slot;
  }
}
