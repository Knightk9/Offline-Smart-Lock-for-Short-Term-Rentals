import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../demo_mode.dart';
import '../lock/lock_client.dart';
import '../pairing/pairing_service.dart';
import '../security/credential_store.dart';
import '../transport/ble_readiness.dart';
import '../transport/lock_transport.dart';
import '../transport/mock_lock_transport.dart';

/// The Khóa tab: the locks this phone is paired with (choose the one in
/// use, rename, unpair each) and the pairing flow for another lock: scan
/// nearby locks, bond through the operating system's pairing dialog (the
/// 6-digit OLED passkey is typed there, never in this screen), receive
/// `RESP_PROVISION_SEED`, save the seed in secure storage.
class PairingScreen extends StatefulWidget {
  const PairingScreen({
    super.key,
    required this.transport,
    required this.credentialStore,
    this.locks = const [],
    this.activeDeviceId,
    this.onPaired,
    this.onSelect,
    this.onRename,
    this.onUnpair,
    this.onUnlock,
    this.onChangeMasterPin,
    this.openSettings,
  });

  final LockTransport transport;
  final CredentialStore credentialStore;

  /// Every lock this phone is paired with, oldest first.
  final List<PairedLock> locks;

  /// The lock in use (PINs, logs), or null while in simulation mode.
  final int? activeDeviceId;

  /// Invoked after `master_seed` and `device_id` have been saved in secure
  /// storage; the new lock becomes the one in use.
  final ValueChanged<PairingResult>? onPaired;

  /// Makes a paired lock the one in use.
  final Future<void> Function(int deviceId)? onSelect;

  /// Renames a paired lock.
  final Future<void> Function(int deviceId, String name)? onRename;

  /// Unpairs one lock (CMD_UNPAIR, then the phone forgets it). Without it
  /// the screen calls [PairingService.unpair] itself.
  final Future<UnpairResult> Function(int deviceId)? onUnpair;

  /// `CMD_UNLOCK` to the lock in use. Null hides the button.
  final Future<LockStatus> Function()? onUnlock;

  /// `CMD_CHANGE_MASTER_PIN` to the lock in use. Null hides the button.
  final Future<LockStatus> Function(String pin)? onChangeMasterPin;

  /// Opens a phone settings page when a scan cannot start (Bluetooth off,
  /// permission denied for good, location off). Null: Android's own pages.
  final Future<void> Function(BleSettingsPage page)? openSettings;

  @override
  State<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends State<PairingScreen> {
  final _scroll = ScrollController();

  List<DiscoveredLock>? _locks;
  DiscoveredLock? _selected;
  PairingResult? _result;
  String? _errorTitle;
  String? _error;

  /// Settings page offered under [_error], if one fixes it.
  BleSettingsPage? _errorSettings;
  bool _scanning = false;
  bool _pairing = false;

  /// The lock being unpaired, if any.
  int? _unpairing;

  bool _unlocking = false;
  bool _changingPin = false;

  bool get _busy =>
      _unpairing != null || _pairing || _unlocking || _changingPin;

  /// What the owner reads when an owner command fails.
  static String _commandError(Object e, {required bool unlock}) {
    final code = e is LockCommandException ? e.code : null;
    return switch (code) {
      BleErrorCode.motorJam when unlock =>
        'Chốt cửa bị kẹt nên khóa chưa mở. Hãy kiểm tra cửa rồi thử lại.',
      BleErrorCode.storageFail when !unlock =>
        'Khóa chưa lưu được PIN chủ mới. PIN chủ cũ vẫn dùng được.',
      BleErrorCode.rateLimited =>
        'Khóa đang tạm ngừng nhận lệnh. Hãy đợi vài phút rồi thử lại.',
      _ =>
        unlock
            ? 'Không mở được khóa. Hãy đứng gần cửa rồi thử lại.'
            : 'Không đổi được PIN chủ. Hãy đứng gần cửa rồi thử lại.',
    };
  }

  /// A real lock was unpaired but the phone kept its Bluetooth bond (iOS,
  /// or the lock was out of reach): ask the owner to forget it in settings.
  bool _forgetDeviceHint = false;

  static String _friendlyError(
    ProvisioningException e, {
    bool unpairing = false,
  }) => switch (e.failure) {
    ProvisioningFailure.bondingCancelled => 'Bạn đã huỷ ghép đôi.',
    ProvisioningFailure.bondingFailed => 'Không ghép đôi được. Hãy kiểm tra lại 6 số trên màn hình khóa rồi thử lại.',
    ProvisioningFailure.notBonded =>
      'Chưa kết nối được với khóa. Hãy thử ghép đôi lại.',
    ProvisioningFailure.invalidState =>
      'Khóa chưa bật chế độ ghép đôi hoặc đã có chủ.',
    ProvisioningFailure.lockNotFound =>
      'Không thấy khóa đã chọn. Hãy đứng gần cửa rồi quét lại.',
    ProvisioningFailure.storageFailed =>
      unpairing
          ? 'Không xoá được thông tin khóa trên điện thoại. Khóa vẫn đang ghép đôi.'
          : 'Không lưu được thông tin khóa trên điện thoại. Hãy thử lại.',
    ProvisioningFailure.confirmFailed =>
      'Khóa chưa xác nhận ghép đôi. Đã xoá dữ liệu tạm, hãy thử lại.',
    ProvisioningFailure.unsupported =>
      'Bản ứng dụng này chưa kết nối Bluetooth được với khóa.',
    ProvisioningFailure.protocolError =>
      'Không liên lạc được với khóa. Hãy đứng gần cửa rồi thử lại.',
    // One sentence naming what to turn on or allow (BleBlocker).
    ProvisioningFailure.bluetoothNotReady => e.message,
  };

  static String _settingsLabel(BleSettingsPage page) => switch (page) {
    BleSettingsPage.app => 'Mở Cài đặt',
    BleSettingsPage.bluetooth => 'Mở cài đặt Bluetooth',
    BleSettingsPage.location => 'Mở cài đặt Vị trí',
  };

  Future<void> _openSettings(BleSettingsPage page) async {
    try {
      await (widget.openSettings ?? const BleReadiness().openSettings)(page);
    } on Object {
      _toast(
        'Không mở được Cài đặt. Hãy mở Cài đặt của điện thoại.',
        error: true,
      );
    }
  }

  PairingService get _service => PairingService(
    transport: widget.transport,
    credentialStore: widget.credentialStore,
  );

  MockLockTransport? get _mock {
    final transport = widget.transport;
    return transport is MockLockTransport ? transport : null;
  }

  @override
  void initState() {
    super.initState();
    _attachMockPrompt(widget.transport);
  }

  @override
  void didUpdateWidget(PairingScreen old) {
    super.didUpdateWidget(old);
    if (old.transport != widget.transport) {
      _detachMockPrompt(old.transport);
      _attachMockPrompt(widget.transport);
    }
  }

  @override
  void dispose() {
    _detachMockPrompt(widget.transport);
    _scroll.dispose();
    super.dispose();
  }

  // The mock lock has no OS behind it, so this screen plays the system
  // pairing dialog. A real transport gets the dialog from Android/iOS.
  void _attachMockPrompt(LockTransport transport) {
    if (transport is MockLockTransport) {
      transport.bondingPrompt = _showMockSystemPairingDialog;
    }
  }

  void _detachMockPrompt(LockTransport transport) {
    if (transport is MockLockTransport &&
        transport.bondingPrompt == _showMockSystemPairingDialog) {
      transport.bondingPrompt = null;
    }
  }

  Future<String?> _showMockSystemPairingDialog(String lockName) {
    if (!mounted) return Future.value();
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _MockSystemPairingDialog(lockName: lockName),
    );
  }

  void _scrollToBanner() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      0,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  Future<void> _scan() async {
    if (_scanning || _pairing) return;
    setState(() {
      _scanning = true;
      _errorSettings = null;
      _error = null;
      _errorTitle = null;
    });
    try {
      final found = await _service.scanLocks();
      if (!mounted) return;
      DiscoveredLock? nextSelected = _selected;
      if (nextSelected != null) {
        final match = found.where(
          (l) => l.id == nextSelected!.id && l.inSetupMode,
        );
        nextSelected = match.isEmpty ? null : match.first;
      }
      setState(() {
        _locks = found;
        _selected = nextSelected;
        _scanning = false;
      });
    } on ProvisioningException catch (e) {
      if (!mounted) return;
      final message = _friendlyError(e);
      setState(() {
        _scanning = false;
        _errorTitle = 'Không tìm được khóa';
        _errorSettings = e.settings;
        _error = message;
      });
      _toast(message, error: true);
    }
  }

  void _selectLock(DiscoveredLock lock) {
    if (_scanning || _pairing) return;
    if (!lock.inSetupMode) {
      final mine = widget.locks.any((l) => l.lockId == lock.id);
      _toast(
        mine
            ? 'Điện thoại đã ghép với khóa này rồi.'
            : 'Khóa này đã có chủ. Hãy đặt lại khóa trước khi ghép đôi.',
        error: !mine,
      );
      return;
    }
    setState(() {
      _selected = lock;
      _errorSettings = null;
      _error = null;
      _errorTitle = null;
    });
  }

  Future<void> _pair() async {
    final lock = _selected;
    if (lock == null || _pairing || _scanning) return;
    setState(() {
      _pairing = true;
      _forgetDeviceHint = false;
      _errorSettings = null;
      _error = null;
      _errorTitle = null;
    });
    try {
      final result = await _service.pairLock(lock: lock);
      if (!mounted) return;
      final updatedLocks = _locks
          ?.map(
            (l) => l.id == lock.id
                ? DiscoveredLock(
                    id: l.id,
                    name: l.name,
                    state: LockAdvertisingState.provisionedNormal,
                    rssi: l.rssi,
                  )
                : l,
          )
          .toList(growable: false);
      setState(() {
        _pairing = false;
        _result = result;
        _selected = null;
        _locks = updatedLocks;
      });
      widget.onPaired?.call(result);
      _scrollToBanner();
      _toast('Đã ghép đôi với ${result.lockName}.');
    } on ProvisioningException catch (e) {
      if (!mounted) return;
      final message = _friendlyError(e);
      setState(() {
        _pairing = false;
        _errorTitle = 'Ghép đôi thất bại';
        _errorSettings = null;
        _error = message;
      });
      _scrollToBanner();
      _toast(message, error: true);
    }
  }

  Future<void> _select(PairedLock lock) async {
    if (_unpairing != null || lock.deviceId == widget.activeDeviceId) return;
    await widget.onSelect?.call(lock.deviceId);
    if (!mounted) return;
    setState(() {
      _result = null;
      _errorSettings = null;
      _error = null;
      _errorTitle = null;
    });
    _toast('Đang dùng ${lock.name}.');
  }

  Future<void> _unlock(PairedLock lock) async {
    final onUnlock = widget.onUnlock;
    if (onUnlock == null || _busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('unlock-dialog'),
        icon: const Icon(Icons.lock_open_rounded),
        title: Text('Mở ${lock.name}?'),
        content: const Text(
          'Cửa sẽ mở ngay khi khóa nhận lệnh. Chỉ mở khi bạn đang ở cửa '
          'hoặc biết rõ ai đang đứng đó.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('unlock-cancel'),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            key: const ValueKey('unlock-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Mở khóa'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _unlocking = true);
    try {
      await onUnlock();
      if (!mounted) return;
      _toast('Đã mở ${lock.name}.');
    } on Object catch (e) {
      if (!mounted) return;
      _toast(_commandError(e, unlock: true), error: true);
    } finally {
      if (mounted) setState(() => _unlocking = false);
    }
  }

  Future<void> _changeMasterPin(PairedLock lock) async {
    final onChange = widget.onChangeMasterPin;
    if (onChange == null || _busy) return;
    final pin = await showDialog<String>(
      context: context,
      builder: (_) => _MasterPinDialog(lockName: lock.name),
    );
    if (pin == null || !mounted) return;
    setState(() => _changingPin = true);
    try {
      await onChange(pin);
      if (!mounted) return;
      _toast('Đã đổi PIN chủ của ${lock.name}.');
    } on Object catch (e) {
      if (!mounted) return;
      _toast(_commandError(e, unlock: false), error: true);
    } finally {
      if (mounted) setState(() => _changingPin = false);
    }
  }

  Future<void> _rename(PairedLock lock) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _RenameDialog(initial: lock.name),
    );
    if (name == null || name == lock.name || !mounted) return;
    try {
      await widget.onRename?.call(lock.deviceId, name);
    } on Object catch (e) {
      debugPrint('Rename failed (${e.runtimeType})');
      if (mounted) _toast('Không đổi được tên khóa. Hãy thử lại.', error: true);
      return;
    }
    if (mounted) _toast('Đã đổi tên thành $name.');
  }

  Future<void> _unpair(PairedLock lock) async {
    if (_unpairing != null) return;
    final last = widget.locks.length <= 1;
    final toDemo = last && DemoMode.enabled;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        return AlertDialog(
          key: const ValueKey('unpair-dialog'),
          icon: const Icon(Icons.link_off_rounded),
          title: Text('Huỷ ghép đôi ${lock.name}?'),
          content: Text(
            'Điện thoại sẽ quên khóa này'
            '${toDemo ? ' và chuyển về Chế độ demo' : ''}.\n\n'
            'Với khóa thật, khóa cũng sẽ được đặt lại để ghép với điện thoại '
            'mới. Các mã PIN đã gửi vẫn dùng được cho đến khi khóa đặt lại xong.',
          ),
          actions: [
            TextButton(
              key: const ValueKey('unpair-cancel'),
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Giữ lại'),
            ),
            FilledButton(
              key: const ValueKey('unpair-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Huỷ ghép đôi'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    setState(() => _unpairing = lock.deviceId);
    final UnpairResult result;
    try {
      final onUnpair = widget.onUnpair;
      result = onUnpair != null
          ? await onUnpair(lock.deviceId)
          : await _service.unpair(deviceId: lock.deviceId);
    } on ProvisioningException catch (e) {
      if (!mounted) return;
      final message = _friendlyError(e, unpairing: true);
      setState(() {
        _unpairing = null;
        _errorTitle = 'Huỷ ghép đôi thất bại';
        _errorSettings = null;
        _error = message;
      });
      _toast(message, error: true);
      return;
    }
    if (!mounted) return;
    final lockStillPaired = !result.simulated && !result.lockNotified;
    setState(() {
      _unpairing = null;
      _forgetDeviceHint = !result.simulated && !result.bondRemoved;
      _result = null;
      _locks = null;
      _selected = null;
      _errorTitle = lockStillPaired ? 'Chưa báo được cho khóa' : null;
      _errorSettings = null;
      _error = lockStillPaired
          ? 'Điện thoại đã quên ${lock.name}, nhưng không liên lạc được với '
                'khóa. Hãy đặt lại khóa trực tiếp trên cửa trước khi ghép đôi '
                'lại.'
          : null;
    });
    _scrollToBanner();
    _toast(switch ((lockStillPaired, toDemo)) {
      (true, true) =>
        'Đã về Chế độ demo, nhưng khóa cần được đặt lại trên cửa.',
      (true, false) => 'Đã huỷ ghép đôi, nhưng khóa cần được đặt lại trên cửa.',
      (false, true) => 'Đã huỷ ghép đôi. Đang ở Chế độ demo.',
      (false, false) => 'Đã huỷ ghép đôi ${lock.name}.',
    }, error: lockStillPaired);
  }

  void _toast(String message, {bool error = false}) {
    final colors = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: error ? TextStyle(color: colors.onError) : null,
          ),
          backgroundColor: error ? colors.error : null,
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final selected = _selected;
    final locks = _locks;
    final mockPasskey = selected == null
        ? null
        : _mock?.mockOledPasskeyFor(selected.id);
    final paired = widget.locks;
    final pairedIds = {
      for (final l in paired)
        if (l.lockId != null) l.lockId!,
    };
    PairedLock? activeLock;
    for (final l in paired) {
      if (l.deviceId == widget.activeDeviceId) activeLock = l;
    }
    final activeName = activeLock?.name;

    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          paired.isEmpty ? 'Ghép đôi khóa' : 'Khóa của bạn',
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 16),
        _StatusBanner(
          result: _result,
          activeName: activeName,
          paired: widget.activeDeviceId != null,
          errorTitle: _errorTitle,
          errorMessage: _error,
          errorAction: switch (_errorSettings) {
            final page? when _error != null => (
              label: _settingsLabel(page),
              onPressed: () => _openSettings(page),
            ),
            _ => null,
          },
        ),
        if (_forgetDeviceHint) ...[
          const SizedBox(height: 16),
          const _ForgetDeviceHint(),
        ],
        const SizedBox(height: 16),
        if (paired.isNotEmpty) ...[
          Card(
            key: const ValueKey('paired-locks'),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Text(
                      'Khóa đã ghép',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Text(
                      paired.length > 1
                          ? 'Chạm vào một khóa để tạo mã PIN và xem nhật ký '
                                'của khóa đó.'
                          : 'Mã PIN và nhật ký là của khóa này.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  for (var i = 0; i < paired.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        indent: 16,
                        endIndent: 16,
                        color: colors.outlineVariant,
                      ),
                    _PairedLockTile(
                      lock: paired[i],
                      active: paired[i].deviceId == widget.activeDeviceId,
                      unpairing: _unpairing == paired[i].deviceId,
                      busy: _busy,
                      onSelect: () => _select(paired[i]),
                      onRename: () => _rename(paired[i]),
                      onUnpair: () => _unpair(paired[i]),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (activeLock != null &&
              (widget.onUnlock != null ||
                  widget.onChangeMasterPin != null)) ...[
            _LockControlsCard(
              lockName: activeLock.name,
              unlocking: _unlocking,
              changingPin: _changingPin,
              onUnlock: widget.onUnlock == null || _busy
                  ? null
                  : () => _unlock(activeLock!),
              onChangeMasterPin: widget.onChangeMasterPin == null || _busy
                  ? null
                  : () => _changeMasterPin(activeLock!),
            ),
            const SizedBox(height: 16),
          ],
        ],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        paired.isEmpty ? '1. Tìm khóa ở gần' : 'Ghép thêm khóa',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      key: const ValueKey('scan-locks'),
                      onPressed: _scanning || _pairing ? null : _scan,
                      icon: _scanning
                          ? const SizedBox.square(
                              key: ValueKey('scan-progress'),
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.bluetooth_searching_rounded),
                      label: Text(_scanning ? 'Đang quét…' : 'Quét khóa'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (locks == null)
                  Text(
                    _scanning
                        ? 'Đang tìm khóa ở gần…'
                        : 'Bật chế độ ghép đôi trên khóa rồi nhấn "Quét khóa".',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  )
                else if (locks.isEmpty)
                  Text(
                    'Chưa thấy khóa nào ở gần. Hãy đứng gần cửa rồi thử lại.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  )
                else
                  Column(
                    children: [
                      for (var i = 0; i < locks.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            indent: 16,
                            endIndent: 16,
                            color: colors.outlineVariant,
                          ),
                        _LockTile(
                          lock: locks[i],
                          pairedHere: pairedIds.contains(locks[i].id),
                          selected: selected?.id == locks[i].id,
                          onTap: _scanning || _pairing
                              ? null
                              : () => _selectLock(locks[i]),
                        ),
                      ],
                    ],
                  ),
              ],
            ),
          ),
        ),
        if (selected != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    paired.isEmpty ? '2. Kết nối với khóa' : 'Kết nối với khóa',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Nhấn "Ghép đôi", sau đó nhập 6 số hiện trên màn hình '
                    'khóa ${selected.name}.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  if (mockPasskey != null) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.monitor_rounded,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Mã 6 số trên khóa (demo): ${_groupPasskey(mockPasskey)}',
                              key: const ValueKey('mock-oled-passkey'),
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    key: const ValueKey('pair-submit'),
                    onPressed: _pairing ? null : _pair,
                    icon: _pairing
                        ? const SizedBox.square(
                            key: ValueKey('pair-progress'),
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.link_rounded),
                    label: Text(_pairing ? 'Đang ghép đôi…' : 'Ghép đôi'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  static String _groupPasskey(String code) =>
      code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : code;
}

/// Mock-only stand-in for the Android/iOS Bluetooth pairing request. Returns
/// the typed passkey, or null when cancelled.
class _MockSystemPairingDialog extends StatefulWidget {
  const _MockSystemPairingDialog({required this.lockName});

  final String lockName;

  @override
  State<_MockSystemPairingDialog> createState() =>
      _MockSystemPairingDialogState();
}

class _MockSystemPairingDialogState extends State<_MockSystemPairingDialog> {
  final _code = TextEditingController();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  bool get _complete => _code.text.length == 6;

  void _submit() {
    if (_complete) Navigator.of(context).pop(_code.text);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      key: const ValueKey('os-pairing-dialog'),
      icon: const Icon(Icons.bluetooth_rounded),
      title: const Text('Ghép đôi Bluetooth'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Cửa sổ xác nhận của điện thoại (demo)',
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Text('Nhập mã 6 số đang hiện trên khóa "${widget.lockName}".'),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('os-passkey'),
            controller: _code,
            autofocus: true,
            keyboardType: TextInputType.number,
            maxLength: 6,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              labelText: 'Mã 6 số',
              counterText: '',
            ),
            style: const TextStyle(
              letterSpacing: 4,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('os-pair-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Huỷ'),
        ),
        FilledButton(
          key: const ValueKey('os-pair-ok'),
          onPressed: _complete ? _submit : null,
          child: const Text('Ghép đôi'),
        ),
      ],
    );
  }
}

/// After unpairing a real lock whose bond the app could not remove.
class _ForgetDeviceHint extends StatelessWidget {
  const _ForgetDeviceHint();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      key: const ValueKey('forget-device-hint'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.settings_bluetooth_rounded, color: colors.primary),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                'Vào Cài đặt Bluetooth của điện thoại, chọn khóa này rồi bấm '
                '"Quên thiết bị". Nếu không, lần ghép đôi sau có thể bị lỗi.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.result,
    required this.activeName,
    required this.paired,
    required this.errorTitle,
    required this.errorMessage,
    this.errorAction,
  });

  final PairingResult? result;
  final String? activeName;
  final bool paired;
  final String? errorTitle;
  final String? errorMessage;

  /// Button under the error, e.g. to open the phone's settings.
  final ({String label, VoidCallback onPressed})? errorAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final Color bg;
    final Color fg;
    final Color accent;
    final IconData icon;
    final String title;
    final String subtitle;

    if (errorMessage != null) {
      bg = colors.errorContainer;
      fg = colors.onErrorContainer;
      accent = colors.error;
      icon = Icons.error_outline_rounded;
      title = errorTitle ?? 'Ghép đôi thất bại';
      subtitle = errorMessage!;
    } else if (result != null) {
      bg = colors.primaryContainer;
      fg = colors.onPrimaryContainer;
      accent = colors.primary;
      icon = Icons.verified_rounded;
      title = 'Ghép đôi thành công';
      subtitle = 'Điện thoại đã ghép đôi với ${result!.lockName}.';
    } else if (paired) {
      bg = colors.primaryContainer;
      fg = colors.onPrimaryContainer;
      accent = colors.primary;
      icon = Icons.verified_user_outlined;
      title = 'Đã ghép đôi với khóa';
      subtitle = activeName == null
          ? 'Điện thoại này tạo được mã PIN và xem được nhật ký của khóa.'
          : 'Đang dùng $activeName: tạo mã PIN và xem nhật ký của khóa này.';
    } else {
      bg = colors.surfaceContainerHigh;
      fg = colors.onSurfaceVariant;
      accent = colors.onSurfaceVariant;
      icon = Icons.bluetooth_searching_rounded;
      title = 'Chưa ghép đôi khóa';
      subtitle = 'Bật chế độ ghép đôi trên khóa rồi nhấn Quét khóa.';
    }

    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('pairing-status-banner'),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: errorMessage != null || result != null || paired
                ? accent.withValues(alpha: 0.3)
                : colors.outlineVariant,
          ),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(icon, color: accent),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: fg,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: fg,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (errorAction case final action?
                      when errorMessage != null) ...[
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      key: const ValueKey('pairing-error-settings'),
                      onPressed: action.onPressed,
                      icon: const Icon(Icons.settings_outlined),
                      label: Text(action.label),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LockTile extends StatelessWidget {
  const _LockTile({
    required this.lock,
    required this.selected,
    required this.onTap,
    this.pairedHere = false,
  });

  final DiscoveredLock lock;

  /// Already paired with this phone.
  final bool pairedHere;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final setup = lock.inSetupMode;
    final fg = selected ? colors.onSecondaryContainer : colors.onSurface;
    final subFg = selected
        ? colors.onSecondaryContainer
        : colors.onSurfaceVariant;

    return ListTile(
      key: ValueKey('lock-${lock.id}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      tileColor: selected ? colors.secondaryContainer : null,
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: setup ? colors.primaryContainer : colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Icon(
          setup ? Icons.lock_open_rounded : Icons.lock_rounded,
          semanticLabel: setup ? 'Sẵn sàng ghép đôi' : 'Khóa đã có chủ',
          color: setup ? colors.primary : colors.onSurfaceVariant,
        ),
      ),
      title: Text(
        lock.name,
        style: theme.textTheme.bodyLarge?.copyWith(
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
      subtitle: Text(
        setup
            ? 'Sẵn sàng ghép đôi'
            : pairedHere
            ? 'Đã ghép với điện thoại này'
            : 'Khóa đã có chủ',
        style: theme.textTheme.bodySmall?.copyWith(color: subFg),
      ),
      trailing: selected
          ? Icon(
              Icons.check_circle_rounded,
              color: colors.primary,
              semanticLabel: 'Đang chọn',
            )
          : (setup
                ? Icon(
                    Icons.radio_button_unchecked_rounded,
                    color: colors.onSurfaceVariant,
                  )
                : null),
      onTap: onTap,
    );
  }
}

/// One paired lock: tap to use it; rename and unpair buttons.
class _PairedLockTile extends StatelessWidget {
  const _PairedLockTile({
    required this.lock,
    required this.active,
    required this.unpairing,
    required this.busy,
    required this.onSelect,
    required this.onRename,
    required this.onUnpair,
  });

  final PairedLock lock;
  final bool active;
  final bool unpairing;
  final bool busy;
  final VoidCallback onSelect;
  final VoidCallback onRename;
  final VoidCallback onUnpair;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hex = lock.deviceId.toRadixString(16).padLeft(8, '0').toUpperCase();
    final fg = active ? colors.onSecondaryContainer : colors.onSurface;
    final subFg = active
        ? colors.onSecondaryContainer
        : colors.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: ListTile(
        key: ValueKey('paired-$hex'),
        selected: active,
        contentPadding: const EdgeInsets.only(left: 8, right: 0),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        tileColor: active ? colors.secondaryContainer : null,
        selectedTileColor: colors.secondaryContainer,
        leading: Icon(
          active
              ? Icons.radio_button_checked_rounded
              : Icons.radio_button_unchecked_rounded,
          color: active ? colors.primary : colors.onSurfaceVariant,
          semanticLabel: active ? 'Đang dùng' : 'Chọn khóa này',
        ),
        title: Text(
          lock.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyLarge?.copyWith(
            fontWeight: FontWeight.w600,
            color: fg,
          ),
        ),
        subtitle: Text(
          [
            if (active) 'Đang dùng',
            'Mã $hex',
            if (lock.simulated) 'demo',
          ].join(' · '),
          style: theme.textTheme.bodySmall?.copyWith(color: subFg),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              key: ValueKey('rename-$hex'),
              tooltip: 'Đổi tên',
              onPressed: busy ? null : onRename,
              icon: const Icon(Icons.edit_rounded),
            ),
            IconButton(
              key: ValueKey('unpair-$hex'),
              tooltip: 'Huỷ ghép đôi',
              color: colors.error,
              onPressed: busy ? null : onUnpair,
              icon: unpairing
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.link_off_rounded),
            ),
          ],
        ),
        onTap: busy || active ? null : onSelect,
      ),
    );
  }
}

/// Asks for a new lock name (1–32 characters).
class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initial});

  final String initial;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  String get _clean => _name.text.trim();

  void _save() {
    if (_clean.isNotEmpty) Navigator.of(context).pop(_clean);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('rename-dialog'),
      title: const Text('Đổi tên khóa'),
      content: TextField(
        key: const ValueKey('rename-field'),
        controller: _name,
        autofocus: true,
        maxLength: CredentialStore.maxNameLength,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(
          labelText: 'Tên khóa',
          hintText: 'Ví dụ: Phòng 201',
        ),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _save(),
      ),
      actions: [
        TextButton(
          key: const ValueKey('rename-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Huỷ'),
        ),
        FilledButton(
          key: const ValueKey('rename-save'),
          onPressed: _clean.isEmpty ? null : _save,
          child: const Text('Lưu'),
        ),
      ],
    );
  }
}

/// Owner commands for the lock in use: open the door, change the keypad
/// master PIN. Each asks for confirmation first.
class _LockControlsCard extends StatelessWidget {
  const _LockControlsCard({
    required this.lockName,
    required this.unlocking,
    required this.changingPin,
    required this.onUnlock,
    required this.onChangeMasterPin,
  });

  final String lockName;
  final bool unlocking;
  final bool changingPin;
  final VoidCallback? onUnlock;
  final VoidCallback? onChangeMasterPin;

  static const _progress = SizedBox.square(
    dimension: 16,
    child: CircularProgressIndicator(strokeWidth: 2),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      key: const ValueKey('lock-controls'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Điều khiển $lockName',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Cần đứng gần khóa để điện thoại kết nối được.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('unlock'),
              onPressed: unlocking ? null : onUnlock,
              icon: unlocking ? _progress : const Icon(Icons.lock_open_rounded),
              label: Text(unlocking ? 'Đang mở khóa…' : 'Mở khóa'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('change-master-pin'),
              onPressed: changingPin ? null : onChangeMasterPin,
              icon: changingPin ? _progress : const Icon(Icons.pin_rounded),
              label: Text(changingPin ? 'Đang đổi PIN chủ…' : 'Đổi PIN chủ'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Asks twice for a new 6-digit master PIN and confirms before sending.
class _MasterPinDialog extends StatefulWidget {
  const _MasterPinDialog({required this.lockName});

  final String lockName;

  @override
  State<_MasterPinDialog> createState() => _MasterPinDialogState();
}

class _MasterPinDialogState extends State<_MasterPinDialog> {
  final _pin = TextEditingController();
  final _repeat = TextEditingController();

  @override
  void dispose() {
    _pin.dispose();
    _repeat.dispose();
    super.dispose();
  }

  static const _len = LockClient.masterPinLength;

  bool get _full => _pin.text.length == _len;
  bool get _mismatch =>
      _repeat.text.length == _len && _repeat.text != _pin.text;
  bool get _ready => _full && _repeat.text == _pin.text;

  void _save() {
    if (_ready) Navigator.of(context).pop(_pin.text);
  }

  InputDecoration _decoration(String label, {String? error}) =>
      InputDecoration(labelText: label, counterText: '', errorText: error);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final digits = [FilteringTextInputFormatter.digitsOnly];
    return AlertDialog(
      key: const ValueKey('master-pin-dialog'),
      icon: const Icon(Icons.pin_rounded),
      title: const Text('Đổi PIN chủ?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'PIN chủ mở được ${widget.lockName} bất cứ lúc nào. Sau khi đổi, '
              'PIN chủ cũ không dùng được nữa. Mã PIN của khách không đổi.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('master-pin-new'),
              controller: _pin,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: _len,
              inputFormatters: digits,
              decoration: _decoration('PIN chủ mới (6 số)'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('master-pin-repeat'),
              controller: _repeat,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: _len,
              inputFormatters: digits,
              decoration: _decoration(
                'Nhập lại PIN chủ mới',
                error: _mismatch ? 'Hai lần nhập chưa giống nhau' : null,
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _save(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('master-pin-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Huỷ'),
        ),
        FilledButton(
          key: const ValueKey('master-pin-save'),
          onPressed: _ready ? _save : null,
          child: const Text('Đổi PIN chủ'),
        ),
      ],
    );
  }
}
