import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../crypto/offline_pin.dart';
import '../transport/lock_transport.dart';

/// One PIN handed to a guest, kept on this phone only.
@immutable
final class IssuedPin {
  const IssuedPin({
    required this.guestName,
    required this.pin,
    required this.type,
    required this.startHourUtc,
    required this.durationHours,
    required this.shortId,
    required this.issuedAt,
    this.revoked = false,
  });

  factory IssuedPin.fromJson(Map<String, dynamic> json) => IssuedPin(
    guestName: json['guest'] as String,
    pin: json['pin'] as String,
    type: PinType.values.byName(json['type'] as String),
    startHourUtc: json['startHourUtc'] as int,
    durationHours: json['durationHours'] as int,
    shortId: json['shortId'] as String,
    issuedAt: DateTime.parse(json['issuedAt'] as String),
    revoked: json['revoked'] as bool? ?? false,
  );

  final String guestName;
  final String pin;
  final PinType type;
  final int startHourUtc;
  final int durationHours;

  /// `pin_short_id` as lowercase hex: `PinHash_8B[0..3]` (SPEC §2.3, §4).
  final String shortId;
  final DateTime issuedAt;

  /// Sent to the lock's Blacklist B with `CMD_BLACKLIST_PIN`.
  final bool revoked;

  IssuedPin asRevoked() => IssuedPin(
    guestName: guestName,
    pin: pin,
    type: type,
    startHourUtc: startHourUtc,
    durationHours: durationHours,
    shortId: shortId,
    issuedAt: issuedAt,
    revoked: true,
  );

  /// `expire_hour_utc` of `CMD_BLACKLIST_PIN`: the UTC hour after which the
  /// lock would refuse this PIN anyway, so it may prune the blacklist entry.
  /// A one-time PIN can only be activated within [activationWindow]; a
  /// permanent PIN never expires.
  int get expireHourUtc => switch (type) {
    PinType.duration => startHourUtc + durationHours,
    PinType.oneTime => startHourUtc + activationWindow.inHours,
    PinType.permanent => 0xFFFFFFFF,
  };

  DateTime get startUtc => DateTime.fromMillisecondsSinceEpoch(
    startHourUtc * Duration.millisecondsPerHour,
    isUtc: true,
  );

  /// Lock rule (SPEC §6, Phase 2): the first entry must fall within 24 h of
  /// the start hour, since the lock only searches `[t_now - 23 .. t_now]`.
  static const activationWindow = Duration(hours: 24);

  /// Whether the lock would accept this PIN at [now]. [usedBefore]: the PIN
  /// already opened the door once (it is then in the lock's whitelist, or in
  /// the used set for a one-time PIN).
  bool acceptedAt(DateTime now, {required bool usedBefore}) {
    final t = now.toUtc();
    if (t.isBefore(startUtc)) return false;
    final activating = t.isBefore(startUtc.add(activationWindow));
    return switch (type) {
      PinType.duration =>
        t.isBefore(startUtc.add(Duration(hours: durationHours))) &&
            (activating || usedBefore),
      PinType.oneTime => activating && !usedBefore,
      PinType.permanent => activating || usedBefore,
    };
  }

  Map<String, dynamic> toJson() => {
    'guest': guestName,
    'pin': pin,
    'type': type.name,
    'startHourUtc': startHourUtc,
    'durationHours': durationHours,
    'shortId': shortId,
    'issuedAt': issuedAt.toUtc().toIso8601String(),
    if (revoked) 'revoked': true,
  };
}

/// Where the guest book is saved.
abstract interface class GuestStorage {
  Future<String?> read();
  Future<void> write(String data);
}

/// `issued_pins.json` in the app's private support directory.
final class FileGuestStorage implements GuestStorage {
  FileGuestStorage([this._dir]);
  final Future<Directory> Function()? _dir;

  Future<File> get _file async {
    final dir = await (_dir ?? getApplicationSupportDirectory)();
    return File('${dir.path}/issued_pins.json');
  }

  @override
  Future<String?> read() async {
    final file = await _file;
    return await file.exists() ? file.readAsString() : null;
  }

  @override
  Future<void> write(String data) async {
    final file = await _file;
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(data, flush: true);
    await tmp.rename(file.path); // Atomic: never a half-written book.
  }
}

/// For tests and the mock build.
final class MemoryGuestStorage implements GuestStorage {
  MemoryGuestStorage([this.data]);
  String? data;

  @override
  Future<String?> read() async => data;

  @override
  Future<void> write(String data) async => this.data = data;
}

/// Issued PINs with guest names, and lookup from a log record's
/// `pin_short_id` back to the guest.
///
/// One file holds the PINs of every paired lock. A book shows only the PINs
/// of its own lock: those whose `pin_short_id` matches its [kPin] (each lock
/// has its own K_PIN), so a PIN is never revoked on the wrong lock.
final class GuestBook extends ChangeNotifier {
  GuestBook({required this.kPin, required this.storage});

  final Uint8List kPin;
  final GuestStorage storage;

  /// Everything in the file, all locks, oldest first.
  final _all = <IssuedPin>[];

  /// This lock's PINs, oldest first.
  final _pins = <IssuedPin>[];

  bool _isMine(IssuedPin p) => shortIdOf(kPin, p.pin) == p.shortId;

  void _select() => _pins
    ..clear()
    ..addAll(_all.where(_isMine));

  /// Newest first.
  List<IssuedPin> get pins => List.unmodifiable(_pins.reversed);

  /// Event types whose `pin_short_id` really is `PinHash_8B[0..3]` (SPEC §4).
  /// BLE events reuse the field for battery voltage; the master PIN is not a
  /// guest PIN.
  static const guestPinEvents = {0x02, 0x04, 0x07};

  static String shortIdOf(Uint8List kPin, String pin) =>
      _hex(pinHash8(kPin, pin).sublist(0, 4));

  static String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// Loads what was saved earlier. A corrupt or undecryptable file is
  /// treated as empty rather than blocking the app.
  Future<void> load() async {
    _all.clear();
    try {
      final text = await storage.read();
      if (text != null) {
        final list = jsonDecode(text) as List;
        _all.addAll(
          list.map((e) => IssuedPin.fromJson(e as Map<String, dynamic>)),
        );
      }
    } on Object catch (e) {
      // Type only: a FormatException message quotes the file (PINs).
      debugPrint('Guest book unreadable (${e.runtimeType}), starting empty');
      _all.clear();
    }
    _select();
    notifyListeners();
  }

  Future<IssuedPin> add({
    required String guestName,
    required String pin,
    required PinType type,
    required int startHourUtc,
    required int durationHours,
    required DateTime issuedAt,
  }) async {
    final name = guestName.trim();
    if (name.isEmpty) throw ArgumentError.value(guestName, 'guestName');
    final entry = IssuedPin(
      guestName: name,
      pin: pin,
      type: type,
      startHourUtc: startHourUtc,
      durationHours: durationHours,
      shortId: shortIdOf(kPin, pin),
      issuedAt: issuedAt,
    );
    _all.add(entry);
    _pins.add(entry);
    notifyListeners();
    await storage.write(jsonEncode(_all));
    return entry;
  }

  /// `PinHash_8B` of [pin], the key the lock blacklists (SPEC §2.3).
  Uint8List pinHashOf(String pin) => pinHash8(kPin, pin);

  /// Marks [pin] revoked after the lock confirmed `CMD_BLACKLIST_PIN`. The
  /// lock blacklists the PIN itself, so every entry with the same PIN is
  /// marked.
  Future<void> markRevoked(String pin) async {
    for (var i = 0; i < _all.length; i++) {
      if (_all[i].pin == pin && _isMine(_all[i])) _all[i] = _all[i].asRevoked();
    }
    _select();
    notifyListeners();
    await storage.write(jsonEncode(_all));
  }

  /// The newest PIN the lock would accept at [now], given the synced [log]
  /// (to know which PINs already opened the door). Null if none.
  IssuedPin? usableAt(DateTime now, Iterable<LogRecord> log) {
    final opened = {
      for (final r in log)
        if (r.eventType == 0x02 && r.resultCode == 0) _hex(r.pinShortId),
    };
    for (final p in _pins.reversed) {
      if (p.revoked) continue;
      if (p.acceptedAt(now, usedBefore: opened.contains(p.shortId))) return p;
    }
    return null;
  }

  /// The guest whose PIN produced [record]; the latest issue wins if the
  /// same PIN was handed out twice. Null when the record is not a PIN event
  /// or no saved PIN matches.
  IssuedPin? guestFor(LogRecord record) {
    if (!guestPinEvents.contains(record.eventType)) return null;
    final id = _hex(record.pinShortId);
    for (final p in _pins.reversed) {
      if (p.shortId == id) return p;
    }
    return null;
  }
}
