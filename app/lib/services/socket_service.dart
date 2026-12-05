import 'dart:async';
import 'room_share_service.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:socket_io_client/socket_io_client.dart' as IO;
import '../config/app_config.dart';
import '../utils/logger.dart';
import '../l10n/tr.dart';
import 'crash_reporter.dart';
import 'token_refresher.dart';
import '../models/incoming_message.dart';
import '../models/message_events.dart';
import '../models/product_layout.dart';

class SocketService {
  static final SocketService _instance = SocketService._internal();
  factory SocketService() => _instance;
  SocketService._internal();

  IO.Socket? _socket;
  String? _token;

  /// Guards for the auth-failure refresh below. The handshake is rejected once
  /// per reconnect attempt, so without these a single expired token would fire
  /// a refresh per attempt, and a token the server still refuses would loop
  /// forever. Reset once a connection actually succeeds.
  bool _refreshingAuth = false;
  int _authRefreshCount = 0;
  static const int _maxAuthRefreshes = 2;

  /// Handlers registered through [on] by the rest of the app (WebRTC signaling
  /// above all). They are kept here, not only on the socket, because
  /// [updateToken] REBUILDS the socket: a token that expires mid-room used to
  /// throw away every WebRTC listener with the old instance, leaving the
  /// signalling channel permanently deaf — offers, answers and ICE candidates
  /// arrived and nothing was listening. That is the "الصوت بيفصل" nobody could
  /// recover from without restarting the app. Re-attached on every socket built
  /// by [connect].
  final Map<String, List<Function(dynamic)>> _appListeners = {};

  /// True once any socket has completed a handshake. A later connect is
  /// therefore a RE-connect — including one on a freshly rebuilt socket, which
  /// never fires `onReconnect` — and listeners have to resync.
  bool _hasEverConnected = false;
  DateTime? _lastReconnectBroadcast;
  Object? _lastReconnectSocket;

  final _dmConversationController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get dmConversationStream => _dmConversationController.stream;


  final _connectionController = StreamController<bool>.broadcast();
  final _messageController = StreamController<SocketMessage>.broadcast();
  final _userEventController = StreamController<SocketUserEvent>.broadcast();
  final _seatUpdateController = StreamController<SeatUpdate>.broadcast();
  final _roomStateController = StreamController<RoomSeatsState>.broadcast();

  final _micQueueController = StreamController<MicQueueState>.broadcast();
  final _reconnectController = StreamController<void>.broadcast();
  Stream<void> get reconnectStream => _reconnectController.stream;
  final _voiceUsersController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get voiceUsersStream => _voiceUsersController.stream;
  final _approveMicController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get approveMicStream => _approveMicController.stream;

  final _seatLockController = StreamController<dynamic>.broadcast();
  Stream<dynamic> get seatLockStream => _seatLockController.stream;

  /// An admin banned this account. Carries the reason and the expiry (null =
  /// permanent) so the app can log out and say why.
  final _bannedController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get bannedStream => _bannedController.stream;

  final _staffAccessChangedController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get staffAccessChangedStream => _staffAccessChangedController.stream;

  /// A DM was refused because of a block in either direction.
  final _dmBlockedController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get dmBlockedStream => _dmBlockedController.stream;

  final _incomingMessageController = StreamController<IncomingMessage>.broadcast();
  Stream<IncomingMessage> get incomingMessageStream => _incomingMessageController.stream;

  final _typingController = StreamController<TypingEvent>.broadcast();
  Stream<TypingEvent> get typingStream => _typingController.stream;

  final _receiptController = StreamController<ReceiptEvent>.broadcast();
  Stream<ReceiptEvent> get receiptStream => _receiptController.stream;

  final _seatEffectController = StreamController<Map>.broadcast();
  Stream<Map> get seatEffectStream => _seatEffectController.stream;

  // Mic invitation: an admin invited this user onto a specific seat. The user
  // answers قبول / رفض and is only seated if they accept.
  final _seatInviteController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get seatInviteStream => _seatInviteController.stream;

  // Outcome of an invitation this user SENT (accepted / refused / expired).
  final _seatInviteResultController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get seatInviteResultStream => _seatInviteResultController.stream;

  /// Answer a mic invitation received on [seatInviteStream].
  void respondToSeatInvite({required String inviteId, required bool accept}) {
    emit('seat_invite_response', {'inviteId': inviteId, 'accept': accept});
    debugPrint('🎤 seat_invite_response invite=$inviteId accept=$accept');
  }
  final _notificationController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get notificationStream => _notificationController.stream;

  // Emitted when the server refuses a room join (e.g. locked room, wrong PIN).
  final _joinDeniedController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get joinDeniedStream => _joinDeniedController.stream;

  // Online presence: the set of currently-online user ids, kept live via
  // presence:snapshot (full roster) and presence:update (single flip).
  final Set<int> _onlineUsers = <int>{};
  final _presenceController = StreamController<Set<int>>.broadcast();
  Stream<Set<int>> get presenceStream => _presenceController.stream;
  Set<int> get onlineUsers => Set.unmodifiable(_onlineUsers);
  bool isUserOnline(int userId) => _onlineUsers.contains(userId);
  void requestOnlineUsers() => emit('get_online_users', {});

  /// Ask the server who is currently in [roomId]. The answer arrives as a
  /// `room_users` event, handled by the room controller.
  void requestRoomUsers(int roomId) => emit('get_room_users', {'roomId': roomId});

  // Step 5: users whose mic passed the perfect-mic self-test (per room session).
  final Set<int> _micVerified = <int>{};
  final _micVerifiedController = StreamController<Set<int>>.broadcast();
  Stream<Set<int>> get micVerifiedStream => _micVerifiedController.stream;
  bool isMicVerified(int userId) => _micVerified.contains(userId);
  void reportMicStatus({required int roomId, required bool ok}) =>
      emit('mic_status', {'roomId': roomId, 'ok': ok});

  Stream<bool> get connectionStream => _connectionController.stream;
  Stream<SocketMessage> get messageStream => _messageController.stream;
  Stream<SocketUserEvent> get userEventStream => _userEventController.stream;
  Stream<SeatUpdate> get seatUpdateStream => _seatUpdateController.stream;
  Stream<RoomSeatsState> get roomStateStream => _roomStateController.stream;

  Stream<MicQueueState> get micQueueStream => _micQueueController.stream;

  final _reactionController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get reactionStream => _reactionController.stream;

  // ✅ REQUIRED by RoomLiveNotifier
  Stream<RoomSeatsState> get roomSeatsStateStream => roomStateStream;

  bool get isConnected => _socket?.connected ?? false;

  // ===============================
// Socket error stream (NEW)
// ===============================
  final StreamController<String> _errorController = StreamController<String>.broadcast();
  Stream<String> get errorStream => _errorController.stream;

  void _emitError(String msg) {
    try { _errorController.add(msg); } catch (e) { debugPrint('[SocketService] _emitError failed: $e'); }
  }

// inside SocketService class



  void sendDmTyping({
    required int conversationId,
    required bool isTyping,
  }) {
    emit('dm_typing', {'conversationId': conversationId, 'isTyping': isTyping});
  }

  String _cleanJwt(String t) {
    var x = t.trim();

    // remove Bearer if someone passed it
    if (x.startsWith('Bearer ')) x = x.substring(7).trim();

    // remove accidental JSON quotes
    if (x.startsWith('"') && x.endsWith('"') && x.length > 2) {
      x = x.substring(1, x.length - 1);
    }

    return x;
  }


  // Seats
  void takeSeat({
    required int roomId,
    required int seatNumber,
    required int userId,
    required String username,
    String? avatarUrl,
    String? avatarFrameUrl, // ✅ ADD THIS
  }) {
    _log('emit take_seat roomId=$roomId seat=$seatNumber userId=$userId');

    // Send multiple keys to support backend differences
    emit('take_seat', {
      'roomId': roomId,
      'seatNumber': seatNumber,
      'userId': userId,
      'username': username,
      if (avatarUrl != null) 'avatarUrl': avatarUrl,
      if (avatarFrameUrl != null) 'avatarFrameUrl': avatarFrameUrl, // ✅
      // optional aliases (backend may use these)
      'seat_number': seatNumber,
      'user_id': userId,
      'name': username,
      if (avatarUrl != null) 'avatar_url': avatarUrl,
    });
  }

  void connect(String token) {
    final jwt = _cleanJwt(token);
    final parts = jwt.split('.');
    if (jwt.isEmpty || parts.length != 3) {
      AppLogger.error('Socket connect aborted: invalid token');
      return;
    }

    // Do not dial with a token the server is guaranteed to reject. The access
    // token lives 24h and the app is often reopened later than that; connecting
    // anyway meant a rejected handshake, socket.io retrying it every few
    // seconds with the SAME dead token, and a server log with hundreds of
    // "jwt expired" stack traces a day (470 counted). Refresh first, then dial.
    if (_isExpired(jwt)) {
      AppLogger.warning('Socket token expired before connect; refreshing first');
      unawaited(_refreshThenConnect());
      return;
    }
    _token = jwt; // ✅ set exactly once

    // dispose old socket
    if (_socket != null) {
      try {
        _socket!.clearListeners();
        _socket!.disconnect();
        _socket!.dispose();
      } catch (e) { debugPrint('[SocketService] swallowed: $e'); }
      _socket = null;
    }

    // setReconnectionAttempts is applied below, and ONLY for a finite cap:
    // leaving the option unset makes the manager default to double.infinity,
    // which is what "unlimited" has to mean here. An int cannot express that,
    // and a negative value silently inverts the guard into "give up at once".
    // WEBSOCKET FIRST. This list was briefly flipped to polling-first
    // (engine.io's own default) to help a phone whose websocket upgrade was
    // refused — one device logged 119 consecutive "HTTP 400, not upgraded"
    // errors. Build 1.0.22+2030 shipped that flip and NOBODY could enter a
    // room: 176 `connect error: timeout` in the client log and not one
    // successful connection, against 48 on 1.0.21.
    //
    // The cause is in this client package, not the server. With polling first,
    // its handshake goes out as a websocket upgrade that still carries
    // `transport=polling` in the query; nginx and engine.io answer 101, the
    // XHR handshake the client is waiting for never arrives, and the socket
    // times out after 20s. Reproducible: polling-first leaves the engine
    // `closed`, websocket-first leaves it `open`. The server is fine —
    // `curl '…?EIO=4&transport=polling'` returns a normal 200 handshake.
    //
    // So websocket first, with polling only as the fallback. The refused-
    // upgrade case above is a REAL problem and is still open, but it costs one
    // device its socket; this cost every device its socket.
    final options = IO.OptionBuilder()
        .setTransports(['websocket', 'polling'])
        .enableAutoConnect()
        .enableReconnection()
        .setReconnectionDelay(1000)
        // SPEC52 #47 — 1, 2, 4, 8, 16 s (+ jitter) for the 5 attempts.
        .setReconnectionDelayMax(16000)
        .setRandomizationFactor(0.3)
        .setAuth({'token': jwt}) // ✅ EXACTLY what server expects
        .build();

    // Applied here rather than in the chain: the option must be ABSENT for
    // unlimited, and OptionBuilder has no way to conditionally skip a setter.
    if (AppConfig.socketReconnectionAttempts > 0) {
      options['reconnectionAttempts'] = AppConfig.socketReconnectionAttempts;
    }

    _socket = IO.io(AppConfig.socketUrl, options);

    _socket!.onConnectError((e) {
      debugPrint("❌ CONNECT ERROR: $e");
      CrashReporter.event('socket', 'connect error: $e', level: 'warn');
      _maybeRefreshAuth(e);
    });

    _socket!.onError((e) {
      debugPrint("❌ SOCKET ERROR: $e");
    });
    _setupListeners();
    _reattachAppListeners();
    _socket!.connect();

    AppLogger.info('Socket connection initiated (auth token set)');
  }



  Future<void> waitUntilConnected({Duration timeout = const Duration(seconds: 5)}) async {
    if (isConnected) return;

    final completer = Completer<void>();
    StreamSubscription<bool>? sub;

    sub = connectionStream.listen((connected) {
      if (connected && !completer.isCompleted) {
        completer.complete();
        sub?.cancel();
      }
    });

    try {
      await completer.future.timeout(timeout);
    } catch (_) {
      // ok
    } finally {
      await sub?.cancel();
    }
  }


  // ── SPEC52 #5 / #47 ──────────────────────────────────────────────────────

  /// True after a 5-attempt reconnect cycle failed (the room shows a banner).
  final ValueNotifier<bool> gaveUp = ValueNotifier<bool>(false);
  int reconnectCount = 0;
  String? lastDisconnectReason;

  /// Start a fresh reconnect cycle (banner button, network back, app resumed).
  void retryNow() {
    final s = _socket;
    if (s == null || s.connected) {
      gaveUp.value = false;
      return;
    }
    gaveUp.value = false;
    try {
      s.connect();
    } catch (e) {
      AppLogger.warning('retry connect failed: $e');
    }
  }

  /// Every 12 s while in a room (also while the room is kept in PiP): renews
  /// this user's mic lease on the server. A missed heartbeat for 45 s turns
  /// the seat to "held"; 5 minutes without one frees it.
  Timer? _heartbeat;
  int? _heartbeatRoomId;

  /// Supplies the voice state sent with the heartbeat (set by the room).
  String Function()? voiceStateProvider;
  bool Function()? micMutedProvider;

  void _startSeatHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(const Duration(seconds: 12), (_) => _beat());
    _beat();
  }

  void _beat() {
    final rid = _heartbeatRoomId;
    if (rid == null) return;
    emit('seat_heartbeat', {
      'roomId': rid,
      if (voiceStateProvider != null) 'voiceState': voiceStateProvider!(),
      if (micMutedProvider != null) 'micMuted': micMutedProvider!(),
    });
  }

  void stopSeatHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = null;
    _heartbeatRoomId = null;
  }

  void disconnect() {
    _socket?.disconnect();
    _socket?.dispose();
    _socket = null;
    _connectionController.add(false);
    AppLogger.info('Socket disconnected');
  }


  // ----------------------------
  // Generic emit/on/off (WebRTC needs this)
  // ----------------------------
  void emit(String event, dynamic data) {
    if (_socket == null || !_socket!.connected) {
      AppLogger.warning('Cannot emit "$event": socket not connected');
      return;
    }
    _socket!.emit(event, data);
  }


  /// Remove only what THIS app registered through [on].
  ///
  /// The blanket `socket.off(event)` this used to be also removed the internal
  /// listeners set up in [_setupListeners], which feed the app's own streams.
  /// WebRTCAudioService re-registers its signalling handlers with an `off`
  /// first, so initialising voice silently killed `voiceUsersStream` — the room
  /// stopped learning who was on a mic — for the rest of the session.
  /// Pass [callback] to remove only THAT handler. Without it every handler for
  /// the event goes, including other services' — which is a footgun: the room
  /// controller cleared `gift_sent` on entering a room and took
  /// GiftSocketService's listener with it, so gift animations stopped firing
  /// app-wide until a restart. Prefer the targeted form for any event more than
  /// one place cares about.
  void off(String event, [Function(dynamic)? callback]) {
    if (callback != null) {
      final handlers = _appListeners[event];
      handlers?.remove(callback);
      if (handlers != null && handlers.isEmpty) _appListeners.remove(event);
      _socket?.off(event, callback);
      return;
    }
    final handlers = _appListeners.remove(event);
    if (handlers == null) return;
    for (final handler in handlers) {
      _socket?.off(event, handler);
    }
  }

  void on(String event, Function(dynamic) callback) {
    _appListeners.putIfAbsent(event, () => []).add(callback);
    // A null socket is not a failure: the handler is stored and attached by the
    // next connect(), so a listener registered before login still works.
    _socket?.on(event, callback);
  }

  /// Re-attach everything registered through [on] to a newly built socket.
  void _reattachAppListeners() {
    final sock = _socket;
    if (sock == null) return;
    for (final entry in _appListeners.entries) {
      for (final cb in entry.value) {
        sock.on(entry.key, cb);
      }
    }
  }

  /// Tell listeners the transport came back. Collapses the burst that arrives
  /// when socket.io fires `reconnect` and `connect` back to back.
  ///
  /// Only for the SAME socket. A socket rebuilt twice within 2 s (two token
  /// refreshes back to back) used to lose its re-join: the first new socket
  /// was closed before the server finished its join_room, the second one's
  /// broadcast was swallowed here, so the live socket never re-joined the
  /// room — the server dropped its heartbeats and showed the user's mic as
  /// "lost connection" while he was talking (2026-12-05).
  void _broadcastReconnect() {
    final now = DateTime.now();
    final last = _lastReconnectBroadcast;
    final sameSocket = identical(_lastReconnectSocket, _socket);
    if (sameSocket && last != null && now.difference(last) < const Duration(seconds: 2)) return;
    _lastReconnectBroadcast = now;
    _lastReconnectSocket = _socket;
    _reconnectController.add(null);
  }



  void leaveMySeat({required int roomId, required int seatNumber}) {
    emit('leave_seat', {'roomId': roomId, 'seatNumber': seatNumber});
  }



  void removeUserFromSeat({
    required int roomId,
    required int seatNumber,
    required int targetUserId,
  }) {
    _log('emit remove_from_seat roomId=$roomId seat=$seatNumber target=$targetUserId');
    emit('remove_from_seat', {
      'roomId': roomId,
      'seatNumber': seatNumber,
      'targetUserId': targetUserId,
    });
  }



  void _log(String m) => debugPrint('📡 SOCKET | $m');

  void setSeatMute({
    required int roomId,
    required int seatNumber,
    required int targetUserId,
    required bool mute,
  }) {
    _log('emit set_seat_mute roomId=$roomId seat=$seatNumber target=$targetUserId mute=$mute');
    emit('set_seat_mute', {
      'roomId': roomId,
      'seatNumber': seatNumber,
      'targetUserId': targetUserId,
      'mute': mute,
    });
  }



  void adminRemoveFromSeat({
    required int roomId,
    required int seatNumber,
    required int targetUserId,
  }) {
    // Only emit the handler that actually exists on backend
    emit('remove_from_seat', {
      'roomId': roomId,
      'seatNumber': seatNumber,
      'targetUserId': targetUserId,
    });
  }

  // ✅ Admin: change seat count
  void setSeatCount({required int roomId, required int seatCount}) {
    emit('set_seat_count', {'roomId': roomId, 'seatCount': seatCount});
  }

  // ----------------------------
  // Voice helpers
  // ----------------------------
  void joinVoice({required int roomId, required int userId}) {
    emit('user_joined_voice', {'roomId': roomId, 'userId': userId});
    AppLogger.info('📣 user_joined_voice room=$roomId user=$userId');
  }

  void sendSeatEffect(Map<String, dynamic> data) {
    _socket?.emit('seat_effect', data);
  }

  void leaveVoice({required int roomId, required int userId}) {
    emit('user_left_voice', {'roomId': roomId, 'userId': userId});
    AppLogger.info('📣 user_left_voice room=$roomId user=$userId');
  }

  void getVoiceUsers({required int roomId}) {
    emit('get_voice_users', {'roomId': roomId});
    AppLogger.info('📣 get_voice_users room=$roomId');
  }

  int? _toInt(dynamic v) {
    if (v == null) return null;
    if (v is int) return v;
    if (v is num) return v.toInt(); // ✅ handles 1.0
    return int.tryParse(v.toString());
  }

  int _toInt0(dynamic v) => _toInt(v) ?? 0;

  void _applyTokenToSocket(String token) {
    final s = _socket;
    if (s == null) return;

    // auth (handshake)
    s.auth = {'token': token};

    // headers (handshake)
    final io = s.io;

    // io.options can be dynamic/nullable depending on socket_io_client version
    final dynamic rawOpts = io.options;

    final Map<String, dynamic> opts =
    (rawOpts is Map) ? Map<String, dynamic>.from(rawOpts) : <String, dynamic>{};

    final dynamic rawExtra = opts['extraHeaders'];
    final Map<String, dynamic> extra =
    (rawExtra is Map) ? Map<String, dynamic>.from(rawExtra) : <String, dynamic>{};

    extra['Authorization'] = 'Bearer $token';
    opts['extraHeaders'] = extra;

    // ✅ write back
    io.options = opts;
  }

  /// The handshake was rejected. When that's because the access token expired,
  /// exchange it and reconnect — the token is captured into the handshake
  /// options at connect() time, so a socket that outlives its token can never
  /// recover on its own, however many times it retries.
  ///
  /// Only an auth rejection qualifies: a network failure has no token to fix,
  /// and a ban must not be retried at all.
  Future<void> _maybeRefreshAuth(dynamic error) async {
    final reason = error.toString().toLowerCase();
    final isAuthFailure =
        reason.contains('invalid token') || reason.contains('no token');
    if (!isAuthFailure) return;

    if (_refreshingAuth) return;
    if (_authRefreshCount >= _maxAuthRefreshes) {
      // Giving up used to mean leaving socket.io to retry the dead token
      // forever — one rejected handshake every few seconds, for as long as the
      // app stayed open. Stop the storm instead, and try a clean refresh later.
      AppLogger.error('Socket auth refresh gave up after $_authRefreshCount attempts; backing off');
      disconnect();
      _scheduleAuthRetry();
      return;
    }

    _refreshingAuth = true;
    _authRefreshCount++;
    try {
      final result = await TokenRefresher.refresh();
      if (result.ok) {
        AppLogger.info('Socket auth refreshed; reconnecting');
        // Forced: the token may be unchanged if another caller just rotated it,
        // but this socket is still the broken one that has to be rebuilt.
        updateToken(result.accessToken!, force: true);
        return;
      }

      // Refresh failed. Stop retrying with a token the server won't accept and
      // leave the session verdict to the Dio interceptor, which owns logout and
      // will reach the same failure on the next request.
      AppLogger.warning('Socket auth refresh failed; disconnecting');
      disconnect();
    } finally {
      _refreshingAuth = false;
    }
  }

  /// `exp` of a JWT, or null when it cannot be read.
  static int? _jwtExpiry(String jwt) {
    try {
      final parts = jwt.split('.');
      if (parts.length != 3) return null;
      final payload = utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
      final map = jsonDecode(payload);
      final exp = map is Map ? map['exp'] : null;
      return exp is num ? exp.toInt() : int.tryParse('$exp');
    } catch (_) {
      return null;
    }
  }

  /// Expired, or about to: a token with under a minute left is not worth a
  /// handshake that the reconnect a minute later will have to redo.
  static bool _isExpired(String jwt) {
    final exp = _jwtExpiry(jwt);
    if (exp == null) return false; // unreadable: let the server decide
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return exp - now < 60;
  }

  Future<void> _refreshThenConnect() async {
    if (_refreshingAuth) return;
    _refreshingAuth = true;
    try {
      final result = await TokenRefresher.refresh();
      if (result.ok) {
        _authRefreshCount = 0;
        connect(result.accessToken!);
      } else if (!result.sessionEnded) {
        // Transient (offline, server down): try again shortly.
        _scheduleAuthRetry();
      }
      // sessionEnded: the Dio interceptor owns logout; nothing to dial.
    } finally {
      _refreshingAuth = false;
    }
  }

  Timer? _authRetryTimer;

  /// One clean refresh-and-reconnect attempt a minute from now.
  void _scheduleAuthRetry() {
    if (_authRetryTimer != null) return;
    _authRetryTimer = Timer(const Duration(seconds: 60), () {
      _authRetryTimer = null;
      _authRefreshCount = 0;
      unawaited(_refreshThenConnect());
    });
  }

  void updateToken(String newToken, {bool force = false}) {
    final jwt = _cleanJwt(newToken);
    if (jwt.isEmpty) return;

    // validate before reconnecting
    final parts = jwt.split('.');
    if (parts.length != 3) {
      AppLogger.error('updateToken aborted: invalid JWT');
      return;
    }

    // A refresh shared between the socket and an HTTP call lands here twice.
    // Rebuilding a healthy socket for a token it already carries would drop the
    // user out of their room for nothing.
    if (!force && jwt == _token && _socket != null && _socket!.connected) {
      return;
    }

    _token = jwt;

    // ✅ Reconnect so socket uses new token in auth handshake
    if (_socket != null) {
      try {
        _socket!.clearListeners();
        _socket!.disconnect();
        _socket!.dispose();
      } catch (e) { debugPrint('[SocketService] swallowed: $e'); }
      _socket = null;
    }

    connect(jwt);
  }


  // ----------------------------
  // Listeners
  // ----------------------------
  void _setupListeners() {
    if (_socket == null) return;

    void _handleMuteChanged(dynamic data) {
      try {
        final map = Map<String, dynamic>.from(data);
        final seatNumber = _toInt(map['seatNumber']) ?? _toInt(map['seat_number']) ?? 0;
        final isMuted = map['isMuted'] ?? map['muted'];

        if (seatNumber == null || seatNumber <= 0) return;

        _seatUpdateController.add(SeatUpdate(
          seatNumber: seatNumber,
          isMuted: isMuted is bool ? isMuted : (isMuted.toString() == 'true'),
          type: SeatUpdateType.muteChanged,
        ));
        AppLogger.info('🎚️ muteChanged seat=$seatNumber muted=$isMuted');
      } catch (e) {
        AppLogger.error('Error parsing muteChanged: $e');
      }
    }

    void handleApprove(dynamic data) {
      try {
        final map = (data is Map) ? Map<String, dynamic>.from(data) : <String, dynamic>{};
        _approveMicController.add(map);
        AppLogger.info('🎧 approveMic parsed=$map');
      } catch (e) {
        AppLogger.error('approveMic parse error: $e');
      }
    }

    // نظام الإدارة changed for this account (appointed, extended, withdrawn,
    // expired, a permission switched). Sent only to the account's own room;
    // staffMeProvider refetches /staff/me and open staff screens close if the
    // access is gone.
    _socket?.on('staff_access_changed', (data) {
      _staffAccessChangedController.add(data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{});
    });

    // The server only sends this to the banned account's own room, and then
    // disconnects them. The app listens so the session ends right away instead
    // of lingering until the token expires.
    _socket?.on('user_banned', (data) {
      try {
        _bannedController.add(data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{});
      } catch (e) { debugPrint('[SocketService] swallowed: $e'); }
    });

    _socket?.on('dm_blocked', (data) {
      try {
        if (data is Map) _dmBlockedController.add(Map<String, dynamic>.from(data));
      } catch (e) { debugPrint('[SocketService] swallowed: $e'); }
    });

    // ✅ DM typing
    _socket?.on('dm_typing', (data) {
      try {
        if (data is Map) {
          final ev = TypingEvent.fromJson(Map<String, dynamic>.from(data));
          _typingController.add(ev);
        }
      } catch (e) { debugPrint('[SocketService] swallowed: $e'); }
    });

    _socket?.on('seat_effect', (data) {
      debugPrint('🎬 seat_effect received: $data');
      _seatEffectController.add(Map<String, dynamic>.from(data));
    });

    _socket?.on('seat_invite', (data) {
      if (data is! Map) return;
      debugPrint('🎤 seat_invite received: $data');
      _seatInviteController.add(Map<String, dynamic>.from(data));
    });

    _socket?.on('seat_invite_result', (data) {
      if (data is! Map) return;
      debugPrint('🎤 seat_invite_result: $data');
      _seatInviteResultController.add(Map<String, dynamic>.from(data));
    });

    _socket!.on('relation_ended', (data) {
      _notificationController.add({
        'type': 'relation_ended',
        'title': 'Relation ended',
        'body': 'Your relation has ended',
        'payload': data is Map ? Map<String, dynamic>.from(data) : {},
      });
    });

// ✅ DM receipts (delivered/read)
    _socket?.on('dm_receipt', (data) {
      try {
        if (data is Map) {
          final ev = ReceiptEvent.fromJson(Map<String, dynamic>.from(data));
          _receiptController.add(ev);
        }
      } catch (e) { debugPrint('[SocketService] swallowed: $e'); }
    });

    _socket!.on('user_joined', (data) {
      try {
        debugPrint('🔥 user_joined RAW: $data');

        final map = Map<String, dynamic>.from(data);

        final event = SocketUserEvent(
          userId: map['userId'],
          username: map['username'] ?? 'User',
          roomId: map['roomId'] ?? 0, // ✅ FIX
          type: UserEventType.joined,
        );

        _userEventController.add(event);
      } catch (e) {
        debugPrint('user_joined parse error: $e');
      }
    });

    _socket!.on('user_left', (data) {
      try {
        debugPrint('🔥 user_left RAW: $data');

        final map = Map<String, dynamic>.from(data);

        final event = SocketUserEvent(
          userId: map['userId'],
          username: map['username'] ?? 'User',
          roomId: map['roomId'] ?? 0, // ✅ FIX
          type: UserEventType.left,
        );

        _userEventController.add(event);
      } catch (e) {
        debugPrint('user_left parse error: $e');
      }
    });

    _socket!.onConnect((_) {
      AppLogger.info('✅ Socket connected!');
      CrashReporter.event('socket', 'connected');
      // The token in hand works; let a future expiry refresh from a clean slate.
      _authRefreshCount = 0;
      _connectionController.add(true);
      // Every connect after the very first one is a recovery, whether socket.io
      // reconnected in place or connect() built a new socket after a token
      // refresh. Both leave stale peer connections behind that only the
      // listeners can clear.
      if (_hasEverConnected) {
        _broadcastReconnect();
      }
      _hasEverConnected = true;
    });


    _socket!.onAny((event, data) {
      AppLogger.info('🧪 onAny event=$event data=$data');
    });

    _socket!.onDisconnect((reason) {
      // Every drop is worth a line: a room going silent for someone almost
      // always starts here, and the reason tells transport from server.
      lastDisconnectReason = '$reason';
      CrashReporter.event('socket', 'disconnected: $reason', level: 'warn');
      AppLogger.info('❌ Socket disconnected');
      _connectionController.add(false);
    });

    // A2 — if the client ever stops trying on its own, start again. With
    // unlimited attempts this should not fire, but when it did the room stayed
    // on screen with dead signalling and no way back short of restarting the
    // app, so the belt-and-braces is worth the four lines.
    // SPEC52 #47 — the 5-attempt cycle is over. No silent infinite retry: the
    // UI shows «انقطع الاتصال» with «إعادة المحاولة», and a new cycle starts on
    // that tap, when the network comes back or the app is resumed.
    _socket!.on('reconnect_failed', (_) {
      AppLogger.warning('⚠️ Socket gave up after ${AppConfig.socketReconnectionAttempts} attempts');
      CrashReporter.event('socket', 'reconnect cycle exhausted', level: 'warn');
      gaveUp.value = true;
    });
    _socket!.on('reconnect_attempt', (_) {
      reconnectCount++;
    });

    _socket!.onReconnect((_) {
      AppLogger.info('🔁 Socket reconnected');

      final t = _token;
      if (t != null && t.isNotEmpty) {
        _applyTokenToSocket(t);
      }
      _broadcastReconnect();
    });

    // ✅ DM message (backend emits this)
    _socket?.on('dm_new_message', (data) {
      try {
        if (data is Map) {
          final msg = IncomingMessage.fromJson(Map<String, dynamic>.from(data));
          _incomingMessageController.add(msg);
        }
      } catch (e) { debugPrint('[SocketService] swallowed: $e'); }
    });

// ✅ optional: conversation list patch event
    _socket?.on('dm_conversation_updated', (data) {
      if (data is Map) {
        _dmConversationController.add(Map<String, dynamic>.from(data));
      }
    });

    _socket?.on('message:new', (data) {
      try {
        if (data is Map) {
          final msg = IncomingMessage.fromJson(Map<String, dynamic>.from(data));
          _incomingMessageController.add(msg);
        }
      } catch (e) { debugPrint('[SocketService] swallowed: $e'); }
    });

    _socket?.on('seat_lock', (data) {
      _seatLockController.add(data);
    });



    _socket!.on('seat_mute_changed', _handleMuteChanged);
    _socket!.on('mute_changed', _handleMuteChanged);
    _socket!.on('seat_muted', _handleMuteChanged);
    _socket!.on('toggle_mute_result', _handleMuteChanged);
    _socket!.on('toggle_mute', _handleMuteChanged);
    _socket!.on('mic_muted', _handleMuteChanged);
    _socket!.on('mic_unmuted', _handleMuteChanged);
    _socket!.on('approve_mic', handleApprove);    // ✅ snake (matches your emit)


    _socket!.on('gift_error', (data) {
      final msg = (data is Map && data['message'] != null)
          ? data['message'].toString()
          : (data?.toString() ?? 'Gift failed');
      _emitError(msg);
    });

    _socket!.on('error', (data) {
      final msg = (data is Map && data['message'] != null)
          ? data['message'].toString()
          : (data?.toString() ?? 'Socket error');
      _emitError(msg);
    });

    // Locked-room gate: server refused entry (missing/wrong 5-digit PIN).
    _socket!.on('join_denied', (data) {
      final map = (data is Map)
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      if (!_joinDeniedController.isClosed) {
        _joinDeniedController.add(map);
      }
    });

    // Presence: full roster snapshot.
    _socket!.on('presence:snapshot', (data) {
      final list = (data is Map) ? data['online'] : null;
      if (list is List) {
        _onlineUsers
          ..clear()
          ..addAll(list.map((e) => _toInt0(e)).where((e) => e > 0));
        if (!_presenceController.isClosed) {
          _presenceController.add(Set.unmodifiable(_onlineUsers));
        }
      }
    });

    // Presence: single user flipped online/offline.
    _socket!.on('presence:update', (data) {
      if (data is! Map) return;
      final uid = _toInt0(data['userId']);
      final online = data['online'] == true;
      if (uid <= 0) return;
      final changed = online ? _onlineUsers.add(uid) : _onlineUsers.remove(uid);
      if (changed && !_presenceController.isClosed) {
        _presenceController.add(Set.unmodifiable(_onlineUsers));
      }
    });

    // Step 5: a seat's mic passed/failed the perfect-mic check.
    _socket!.on('mic_verified', (data) {
      if (data is! Map) return;
      final uid = _toInt0(data['userId']);
      final ok = data['ok'] == true;
      if (uid <= 0) return;
      final changed = ok ? _micVerified.add(uid) : _micVerified.remove(uid);
      if (changed && !_micVerifiedController.isClosed) {
        _micVerifiedController.add(Set.unmodifiable(_micVerified));
      }
    });

    // Ask for the roster right after (re)connect.
    requestOnlineUsers();



    // ✅ WebRTC/Voice events: keep them available for WebRTCAudioService via .on(...)
    // (No parsing here; WebRTCAudioService reads them directly.)
    _socket!.on('voice_users', (data) {
      try {
        final map = (data is Map) ? Map<String, dynamic>.from(data) : <String, dynamic>{};

        final roomId = _toInt0(map['roomId'] ?? map['room_id']);
        final rawUsers = map['users'];

        final users = (rawUsers is List)
            ? rawUsers.map((e) {
          if (e is int) return e;
          if (e is num) return e.toInt();
          return int.tryParse('$e') ?? -1;
        }).where((id) => id > 0).toList()
            : <int>[];

        _voiceUsersController.add({
          'roomId': roomId,
          'users': users,
        });

        AppLogger.info('🎧 voice_users parsed roomId=$roomId users=$users raw=$data');
      } catch (e) {
        AppLogger.error('Error parsing voice_users: $e');
      }
    });


    _socket!.on('user_joined_voice', (data) {
      AppLogger.info('🎧 user_joined_voice raw=$data');
    });
    _socket!.on('user_left_voice', (data) {
      AppLogger.info('🎧 user_left_voice raw=$data');
    });
    _socket!.on('webrtc_offer', (data) {
      AppLogger.info('🎧 webrtc_offer raw=$data');
    });
    _socket!.on('webrtc_answer', (data) {
      AppLogger.info('🎧 webrtc_answer raw=$data');
    });
    _socket!.on('webrtc_ice_candidate', (data) {
      AppLogger.info('🎧 webrtc_ice_candidate raw=$data');
    });





    // Gifts: gift_sent / gift_legendary_incoming / gift_broadcast events
    // are consumed by GiftSocketService (app/lib/gifts/services/gift_socket_service.dart).
    // SocketService no longer parses gift payloads.

    _socket?.on('dm_reaction_updated', (data) {
      // { conversationId, messageId, reactions: { "❤️": 2, "😂": 1 }, myReaction: "❤️" }
      try {
        if (data is Map) {
          _reactionController.add(Map<String, dynamic>.from(data));
        }
      } catch (e) { debugPrint('[SocketService] swallowed: $e'); }
    });

    _socket!.on('notification:new', (data) {
      if (data is Map) {
        _notificationController.add(Map<String, dynamic>.from(data));
      }
    });
    // Admin global broadcast (control-panel mass message). Surfaces through the
    // notification stream so every connected user sees it as an in-app banner.
    _socket!.on('admin_broadcast', (data) {
      if (data is Map) {
        _notificationController.add({
          'type': 'admin_broadcast',
          'title': data['title']?.toString() ?? '',
          'body': data['message']?.toString() ?? '',
          'payload': Map<String, dynamic>.from(data),
        });
      }
    });
    _socket!.on('follow_request', (data) {
      if (data is Map) {
        _notificationController.add({
          'type': 'follow_request',
          'title': 'New follow request',
          'body': '${(data['fromUser'] as Map?)?['name'] ?? 'Someone'} sent you a follow request',
          'payload': data,
        });
      }
    });
    _socket!.on('follow_accepted', (data) {
      if (data is Map) {
        _notificationController.add({
          'type': 'follow_accepted',
          'title': 'Follow request accepted',
          'body': '${(data['byUser'] as Map?)?['name'] ?? 'Someone'} accepted your follow request',
          'payload': data,
        });
      }
    });
    _socket!.on('follow_rejected', (data) {
      _notificationController.add({
        'type': 'follow_rejected',
        'title': 'Follow request rejected',
        'body': 'Your follow request was rejected',
        'payload': data is Map ? Map<String, dynamic>.from(data) : {},
      });
    });

    // Chat
    _socket!.on('new_message', (data) {
      try {
        final message = SocketMessage.fromJson(Map<String, dynamic>.from(data));
        _messageController.add(message);
      } catch (e) {
        AppLogger.error('Error parsing new_message: $e');
      }
    });

    _socket!.on('room_message_rejected', (data) {
      if (data is Map) _roomMessageRejected.add(Map<String, dynamic>.from(data));
    });

    _socket!.on('seat_error', (data) {
      if (data is Map && (data['code'] == 'MIC_REQUEST_REQUIRED' || data['code'] == 'MOVE_FAILED')) {
        final message = data['message']?.toString();
        if (message != null && message.isNotEmpty) _errorController.add(message);
      }
    });

    // Typing
    _socket!.on('typing', (data) {
      try {
        final event = SocketUserEvent.fromJson(
          Map<String, dynamic>.from(data),
          UserEventType.typing,
        );
        _userEventController.add(event);
      } catch (e) {
        AppLogger.error('Error parsing typing: $e');
      }
    });

    // Seats snapshot
    _socket!.on('room_seats_state', (data) {
      try {
        final state = RoomSeatsState.fromJson(Map<String, dynamic>.from(data));
        _roomStateController.add(state);
      } catch (e) {
        AppLogger.error('Error parsing room_seats_state: $e');
      }
    });

    // Seat updates
    _socket!.on('seat_occupied', (data) {
      try {
        final update = SeatUpdate.fromJson(
          Map<String, dynamic>.from(data),
          SeatUpdateType.occupied,
        );
        _seatUpdateController.add(update);
      } catch (e) {
        AppLogger.error('Error parsing seat_occupied: $e');
      }
    });

    _socket!.on('seat_released', (data) {
      try {
        final update = SeatUpdate.fromJson(
          Map<String, dynamic>.from(data),
          SeatUpdateType.vacated,
        );
        _seatUpdateController.add(update);
      } catch (e) {
        AppLogger.error('Error parsing seat_released: $e');
      }
    });

    // Mic queue
    _socket!.on('mic_queue_updated', (data) {
      try {
        final map = Map<String, dynamic>.from(data);
        final roomId = _toInt0(map['roomId'] ?? map['room_id']);

        final raw = (map['queue'] as List?) ?? const [];
        final q = raw
            .map((e) => _toInt(e) ?? 0)
            .where((x) => x != 0)
            .toList();


        _micQueueController.add(MicQueueState(roomId: roomId, queueUserIds: q));
      } catch (e) {
        AppLogger.error('Error parsing mic_queue_updated: $e');
      }
    });




  }

  // ----------------------------
  // Room ops
  // ----------------------------
  // Backward-compatible overload kept for legacy callers.
  void joinRoomLegacy(int roomId, int userId, String username) {
    joinRoom(roomId: roomId, userId: userId, username: username);
  }

  void joinRoom({
    required int roomId,
    required int userId,
    required String username,
    String? code, // 5-digit PIN for locked rooms (only the owner may omit it)
    // الدخول المخفي: the user answered "نعم" to entering a locked room without
    // the PIN. Only a request — the server re-checks HIDDEN_MODE itself.
    bool hiddenBypass = false,
  }) {
    emit('join_room', {
      'roomId': roomId,
      'userId': userId,
      'username': username,
      if (RoomShareService.joinTokens[roomId] != null) 'shareToken': RoomShareService.joinTokens[roomId],
      if (code != null && code.isNotEmpty) 'code': code,
      if (hiddenBypass) 'hiddenBypass': true,
      // SPEC52 #5/#47/#48 — this client sends seat_heartbeat (the server stops
      // using engine pongs for its lease), plus why/how often it reconnected.
      'seatLeaseVersion': 1,
      'reconnectCount': reconnectCount,
      if (lastDisconnectReason != null) 'lastDisconnectReason': lastDisconnectReason,
    });
    _heartbeatRoomId = roomId;
    _startSeatHeartbeat();
    // ONE event. `join_room` on the server already answers with the full
    // seats snapshot (emitRoomState), the roster (`room_users`), the mic
    // queue and the music state. The six extra emits that used to follow it
    // were either names the server never handled (`room:join`,
    // `get_room_seats_state`, `request_room_seats_state`, `get_room_state`,
    // `room_seats_state:get` — dead on arrival) or a second `init_room_seats`
    // that re-broadcast the snapshot to the WHOLE room on every entry. Nine
    // socket round-trips per entry, seven of them for nothing; that was a
    // measurable part of "دخول الغرف بطيء".
    AppLogger.info('🚪 Joined room $roomId as $username');

  }


  void leaveRoom({
    required int roomId,
    required int userId,
  }) {
    stopSeatHeartbeat(); // SPEC52 #5 — an explicit leave frees the mic now

    emit('leave_room', {'roomId': roomId, 'userId': userId});
    AppLogger.info('🚪 Left room $roomId');
  }

  // Backward-compatible overload kept for legacy callers.
  void leaveRoomLegacy(int roomId, int userId) {
    leaveRoom(roomId: roomId, userId: userId);
  }

  // Legacy helper that existed in socket_service_impl.dart
  void initRoomSeats(int roomId) {
    emit('init_room_seats', {'roomId': roomId});
  }

  // Legacy helper that existed in socket_service_impl.dart
  void requestMicAccess(
      int roomId,
      int seatNumber,
      int userId,
      String username,
      String? avatarUrl,
      ) {
    takeSeat(
      roomId: roomId,
      seatNumber: seatNumber,
      userId: userId,
      username: username,
      avatarUrl: avatarUrl,
    );
  }

  // Legacy helper that existed in socket_service_impl.dart
  void leaveSeatRoom(int roomId, int userId, int seatNumber) {
    emit('leave_seat', {
      'roomId': roomId,
      'userId': userId,
      'seatNumber': seatNumber,
    });
  }

  // Legacy helper that existed in socket_service_impl.dart
  void toggleSelfMute(int roomId, int seatNumber, bool isMuted) {
    toggleMute(
      roomId: roomId,
      seatNumber: seatNumber,
      isMuted: isMuted,
    );
  }

  // Chat helpers
  void sendMessage({
    required int roomId,
    required int userId,
    required String username,
    required String message,
  }) {
    emit('send_message', {
      'roomId': roomId,
      'userId': userId,
      'username': username,
      'message': message,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
  }

  void sendRoomMessage({
    required int roomId,
    required int userId,
    required String username,
    required String message,
  }) {
    sendMessage(roomId: roomId, userId: userId, username: username, message: message);
  }

  /// صور في شات الروم — the picture is already uploaded (/upload/image); the
  /// server checks the VIP bar and answers `room_message_rejected` if not.
  void sendRoomImage({
    required int roomId,
    required int userId,
    required String username,
    required String imageUrl,
  }) {
    emit('send_message', {
      'roomId': roomId,
      'userId': userId,
      'username': username,
      'message': '',
      'imageUrl': imageUrl,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
  }

  final StreamController<Map<String, dynamic>> _roomMessageRejected =
      StreamController.broadcast();
  /// `{code, message, minVip?}` when the server refuses a room message.
  Stream<Map<String, dynamic>> get roomMessageRejectedStream => _roomMessageRejected.stream;

  void sendTyping({
    required int roomId,
    required int userId,
    required String username,
    required bool isTyping,
  }) {
    emit('typing', {'roomId': roomId, 'userId': userId, 'username': username, 'isTyping': isTyping});
  }

  // Mic queue
  void requestMic({required int roomId}) => emit('request_mic', {'roomId': roomId});
  void cancelMicRequest({required int roomId}) => emit('cancel_mic_request', {'roomId': roomId});
  void approveMic({required int roomId, required int userId}) => emit('approve_mic', {'roomId': roomId, 'userId': userId});
  void rejectMic({required int roomId, required int userId}) => emit('reject_mic', {'roomId': roomId, 'userId': userId});

  // Seats
  void leaveSeat({required int roomId, required int seatNumber}) => emit('leave_seat', {'roomId': roomId, 'seatNumber': seatNumber});
  // Per-room desired state. A trailing send coalesces rapid taps without
  // dropping the last one. A newer request invalidates older acknowledgements.
  final Map<int, Map<String, dynamic>> _desiredMuted = {};
  final Map<int, Timer> _muteTimers = {};
  final Map<int, DateTime> _lastMuteSent = {};

  bool? desiredMuteForRoom(int roomId) => _desiredMuted[roomId]?['isMuted'] as bool?;

  void clearPendingMute(int roomId) {
    _muteTimers.remove(roomId)?.cancel();
    _desiredMuted.remove(roomId);
    _lastMuteSent.remove(roomId);
  }

  void toggleMute({
    required int roomId,
    required int seatNumber,
    required bool isMuted,
    int? userId,
  }) {
    final payload = <String, dynamic>{
      'roomId': roomId,
      'seatNumber': seatNumber,
      'isMuted': isMuted,
      if (userId != null) 'userId': userId,
      if (userId != null) 'targetUserId': userId,
    };
    _desiredMuted[roomId] = payload;
    _muteTimers.remove(roomId)?.cancel();
    final elapsed = DateTime.now().difference(
      _lastMuteSent[roomId] ?? DateTime.fromMillisecondsSinceEpoch(0));
    final delay = (400 - elapsed.inMilliseconds).clamp(0, 400);
    _muteTimers[roomId] = Timer(Duration(milliseconds: delay),
      () => _sendDesiredMute(roomId, payload, 0));
  }

  /// Implicit ack: the server echoed our own seat's mute state. If it matches
  /// the pending desired value the send is done and the desired value is
  /// dropped, so later server (admin) mutes are accepted as-is.
  void acknowledgeMuteEcho(int roomId, bool serverMuted) {
    final d = _desiredMuted[roomId];
    if (d == null) return;
    if (d['isMuted'] == serverMuted) {
      _muteTimers.remove(roomId)?.cancel();
      _desiredMuted.remove(roomId);
    }
  }

  void _sendDesiredMute(int roomId, Map<String, dynamic> payload, int retry) {
    if (!identical(_desiredMuted[roomId], payload)) return;
    if (!isConnected) {
      _desiredMuted.remove(roomId); // cannot send: no longer pending
      return;
    }
    _lastMuteSent[roomId] = DateTime.now();
    // Old servers have no ack: bounded retries (max 2) are idempotent; the
    // matching seat_mute_changed echo stops them via acknowledgeMuteEcho().
    _muteTimers[roomId] = Timer(const Duration(seconds: 4), () {
      if (!identical(_desiredMuted[roomId], payload)) return;
      if (retry < 2) {
        _sendDesiredMute(roomId, payload, retry + 1);
      } else {
        _desiredMuted.remove(roomId); // retries exhausted
        _emitError(tr('تعذر تغيير حالة المايك، تأكد من الإنترنت',
            'Could not change mic state, check your internet'));
      }
    });
    _socket!.emitWithAck('toggle_mute', payload, ack: (dynamic ack) {
      if (!identical(_desiredMuted[roomId], payload) || ack is! Map) return;
      if (ack['ok'] != true && ack['ok'] != false) return;
      _muteTimers.remove(roomId)?.cancel();
      _desiredMuted.remove(roomId);
      if (ack['ok'] == false || ack['muted'] != payload['isMuted']) {
        emit('init_room_seats', {'roomId': roomId});
      }
    });
  }

  void dispose() {
    for (final timer in _muteTimers.values) { timer.cancel(); }
    _muteTimers.clear();
    _desiredMuted.clear();
    // Disconnect first so the socket doesn't try to emit to closed controllers.
    _socket?.clearListeners();
    _socket?.disconnect();
    _socket?.dispose();
    _socket = null;

    _connectionController.close();
    _reconnectController.close();
    _messageController.close();
    _userEventController.close();
    _seatUpdateController.close();
    _roomStateController.close();
    _micQueueController.close();
    _voiceUsersController.close();
    _approveMicController.close();
    _errorController.close();
    _typingController.close();
    _receiptController.close();
    _reactionController.close();
    _notificationController.close();
    _seatEffectController.close();
    _seatInviteController.close();
    _seatInviteResultController.close();
    _seatLockController.close();
    _incomingMessageController.close();
    _dmConversationController.close();
  }
}

// ===========================
// Models (same as yours)
// ===========================

class SocketMessage {
  final int messageId;
  final int roomId;
  final int userId;
  final String username;
  final String message;
  final int timestamp;
  final String? avatar;
  // Group 12: level-tiered + custom chat bubbles.
  final int level;
  final int vipLevel;

  /// SPEC52 #7 — server-decided VIP name colour (null = default).
  final String? nameColor;

  /// A20 — the PUBLIC six-digit id. The profile card opened from a chat
  /// message used to fall back to the internal row id, which is not the
  /// number anyone can search, report or block by.
  final int? displayId;
  final String? bubbleUrl;

  /// صور في شات الروم — 'image' messages carry a picture and no text.
  final String type;
  final String? imageUrl;
  bool get isImage => type == 'image' && (imageUrl ?? '').isNotEmpty;

  /// Where that bubble design's EMPTY inner box is, per لوحة التحكم. Drives
  /// both the text padding and the 9-slice, so the writing stays inside the
  /// bubble however the artwork is decorated.
  final ProductLayout bubbleLayout;

  /// Icon urls of the writer's شارات (achievements), newest first and capped
  /// server-side — drawn under his name in the bubble.
  final List<String> badges;

  SocketMessage({
    required this.messageId,
    required this.roomId,
    required this.userId,
    required this.username,
    required this.message,
    required this.timestamp,
    this.avatar,
    this.level = 1,
    this.vipLevel = 0,
    this.nameColor,
    this.displayId,
    this.bubbleUrl,
    this.type = 'text',
    this.imageUrl,
    this.bubbleLayout = ProductLayout.empty,
    this.badges = const [],
  });

  factory SocketMessage.fromJson(Map<String, dynamic> json) {
    int _i(dynamic v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      return int.tryParse('$v') ?? 0;
    }

    return SocketMessage(
      messageId: _i(json['id'] ?? json['messageId']),
      roomId: _i(json['roomId']),
      userId: _i(json['userId']),
      username: (json['username'] ?? '') as String,
      message: (json['message'] ?? json['content'] ?? '') as String,
      timestamp: _i(json['timestamp'] ?? DateTime.now().millisecondsSinceEpoch),
      avatar: json['avatar'] as String? ?? json['avatarUrl'] as String?,
      level: _i(json['level'] ?? 1),
      vipLevel: _i(json['vipLevel'] ?? 0),
      nameColor: json['nameColor']?.toString(),
      displayId: json['displayId'] == null ? null : _i(json['displayId']),
      bubbleUrl: json['bubbleUrl'] as String?,
      type: (json['type'] ?? 'text').toString(),
      imageUrl: json['imageUrl'] as String?,
      bubbleLayout: ProductLayout.parse(json['bubbleMeta']),
      badges: (json['badges'] as List?)
              ?.map((e) => e?.toString() ?? '')
              .where((e) => e.isNotEmpty)
              .toList() ??
          const [],
    );
  }
}

enum UserEventType { joined, left, typing }

class SocketUserEvent {
  final int userId;
  final String username;
  final int roomId;
  final UserEventType type;
  final bool? isTyping;

  SocketUserEvent({
    required this.userId,
    required this.username,
    required this.roomId,
    required this.type,
    this.isTyping,
  });

  factory SocketUserEvent.fromJson(Map<String, dynamic> json, UserEventType type) {
    int _i(dynamic v) => int.tryParse('$v') ?? 0;

    return SocketUserEvent(
      userId: _i(json['userId']),
      username: (json['username'] ?? '') as String,
      roomId: _i(json['roomId']),
      type: type,
      isTyping: json['isTyping'] as bool?,
    );
  }
}

enum SeatUpdateType { occupied, vacated, muteChanged }

class SeatUpdate {
  final int? seatNumber;
  final int? userId;
  final String? username;
  final String? avatarUrl;
  final String? avatarFrameUrl; // ✅ FIX: carry frame URL through seat events
  final int? level;
  final bool? isMuted;
  final SeatUpdateType type;

  SeatUpdate({
    this.seatNumber,
    this.userId,
    this.username,
    this.avatarUrl,
    this.avatarFrameUrl, // ✅ FIX
    this.level,
    this.isMuted,
    required this.type,
  });

  factory SeatUpdate.fromJson(Map<String, dynamic> json, SeatUpdateType type) {
    int? _ni(dynamic v) {
      if (v == null) return null;
      if (v is int) return v;
      if (v is num) return v.toInt();
      return int.tryParse('$v');
    }

    bool? _nb(dynamic v) {
      if (v == null) return null;
      if (v is bool) return v;
      return v.toString() == 'true';
    }

    return SeatUpdate(
      seatNumber: _ni(
          json['seatNumber'] ?? json['seat_number'] ?? json['number']),
      userId: _ni(json['userId'] ?? json['user_id']),
      username: (json['username'] ?? json['name']) as String?,
      avatarUrl: (json['avatarUrl'] ?? json['avatar_url']) as String?,
      // ✅ FIX: parse all possible frame key names the backend may send
      avatarFrameUrl: (json['avatarFrameUrl'] ?? json['frameImageUrl'] ?? json['avatar_frame_url'])?.toString(),
      level: _ni(json['level']),
      isMuted: _nb(json['isMuted'] ?? json['muted']),
      type: type,
    );
  }
}

/// Shared identity supplied by mic queues and supporter rankings.
class RoomParticipant {
  final int userId;
  final String name;
  final String? avatar;
  final num amount;
  const RoomParticipant({required this.userId, required this.name, this.avatar, this.amount = 0});

  static List<RoomParticipant> parseList(dynamic value) {
    if (value is! List) return const [];
    return value.whereType<Map>().map((item) => RoomParticipant(
      userId: int.tryParse('${item['userId']}') ?? 0,
      name: (item['name'] ?? '').toString(),
      avatar: item['avatar']?.toString(),
      amount: num.tryParse('${item['amount']}') ?? 0,
    )).where((item) => item.userId > 0).toList();
  }
}

List<int> parseRoomUserIds(dynamic value) => value is List
    ? value.map((id) => int.tryParse('$id')).whereType<int>().where((id) => id > 0).toList()
    : const [];

class RoomSeatsState {
  final int? seq;
  final int roomId;
  final bool chatLocked;
  final List<int> chatBlockedUserIds;
  final bool micRequestRequired;
  final List<RoomParticipant> topSupporters;
  final int membersCount;
  final int ownerId;
  final List<int> adminIds;
  final List<int> lockedSeats; // ✅ NEW
  final List<int> mutedSeats;

  /// Server boot id; changes on restart (seq counters reset).
  final String? bootId;

  /// ✅ NEW: how many seats this room has
  final int seatCount;

  /// backend may send only occupied seats
  final List<SeatData> seats;

  /// CP partners sitting on mics right now, and the effect their CP level
  /// earns (server 2026-09-26). Drawn only for neighbouring seats.
  final List<CpSeatLink> cpLinks;

  RoomSeatsState({
    this.seq,
    required this.roomId,
    this.chatLocked = false,
    this.chatBlockedUserIds = const [],
    this.micRequestRequired = false,
    this.topSupporters = const [],
    this.membersCount = 0,
    required this.ownerId,
    required this.adminIds,
    required this.seatCount,
    required this.seats,
    required this.lockedSeats,
    this.mutedSeats = const [],
    this.cpLinks = const [],
    this.bootId,
  });

  factory RoomSeatsState.fromJson(Map<String, dynamic> json) {
    int _i(dynamic v) => int.tryParse('$v') ?? 0;

    final rid = _i(json['roomId'] ?? json['room_id']);
    final owner = _i(json['ownerId'] ?? json['owner_id']);

    final rawLocked = (json['lockedSeats'] ?? json['locked_seats'] ?? const []) as List;
    final lockedSeats = rawLocked
        .map((e) => int.tryParse('$e'))
        .whereType<int>()
        .where((x) => x > 0)
        .toList();

    final rawMuted = (json['mutedSeats'] ?? json['muted_seats'] ?? const []) as List;
    final mutedSeats = rawMuted
        .map((e) => int.tryParse('$e'))
        .whereType<int>()
        .where((x) => x > 0)
        .toList();

    // ✅ NEW: read seatCount from backend keys (support many names)
    final seatCount = _i(
      json['seatCount'] ??
          json['seatsCount'] ??
          json['seats_count'] ??
          json['maxSeats'] ??
          (json['room'] is Map ? (json['room']['maxSeats']) : null) ??
          json['max_seats'] ??
          json['capacity'],
    );

    final rawAdmins = (json['adminIds'] ??
        json['admins'] ??
        json['admin_ids'] ??
        const [])
    as List;
    final adminIds = rawAdmins
        .map((e) {
      if (e is Map) return _i(e['id'] ?? e['userId']);
      return _i(e);
    })
        .where((id) => id != 0)
        .toList();

    final rawSeats = (json['seats'] ?? const []) as List;
    final seats = rawSeats
        .map((s) => SeatData.fromJson(Map<String, dynamic>.from(s)))
        .toList();

    // fallback if backend didn't send seatCount (very important)
    final fallbackCount = seats.isEmpty
        ? 1
        : seats.map((s) => s.seatNumber).reduce((a, b) => a > b ? a : b);

    return RoomSeatsState(
      seq: int.tryParse('${json['seq']}'),
      bootId: json['bootId']?.toString(),
      roomId: rid,
      chatLocked: json['chatLocked'] == true,
      chatBlockedUserIds: parseRoomUserIds(json['chatBlockedUserIds']),
      micRequestRequired: json['micRequestRequired'] == true,
      topSupporters: RoomParticipant.parseList(json['topSupporters']),
      membersCount: _i(json['membersCount']),
      ownerId: owner,
      adminIds: adminIds,
      seatCount: seatCount > 0 ? seatCount : fallbackCount,
      seats: seats,
      lockedSeats: lockedSeats,
      mutedSeats: mutedSeats,
      cpLinks: ((json['cpLinks'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => CpSeatLink.fromJson(Map<String, dynamic>.from(e)))
          .where((l) => l.effectKey != null)
          .toList(),
    );
  }
}

/// Two CP partners on the mics and the effect their level earns.
class CpSeatLink {
  final int userA;
  final int userB;
  final int level;
  final String? effectKey;
  final int durationSec;
  final double animationSpeed;
  final int priority;

  const CpSeatLink({
    required this.userA,
    required this.userB,
    required this.level,
    this.effectKey,
    this.durationSec = 0,
    this.animationSpeed = 1,
    this.priority = 0,
  });

  factory CpSeatLink.fromJson(Map<String, dynamic> j) {
    final fx = j['effect'] is Map ? Map<String, dynamic>.from(j['effect'] as Map) : null;
    return CpSeatLink(
      userA: (j['userA'] as num?)?.toInt() ?? 0,
      userB: (j['userB'] as num?)?.toInt() ?? 0,
      level: (j['level'] as num?)?.toInt() ?? 0,
      effectKey: fx?['key'] as String?,
      durationSec: (fx?['durationSec'] as num?)?.toInt() ?? 0,
      animationSpeed: (fx?['animationSpeed'] as num?)?.toDouble() ?? 1,
      priority: (fx?['priority'] as num?)?.toInt() ?? 0,
    );
  }

  String get id => '${userA < userB ? userA : userB}-${userA < userB ? userB : userA}-$effectKey';
}


class SeatData {
  final int seatNumber;
  final int? userId;
  final int? displayId;
  final int vipLevel;

  /// SPEC52 #7 — server-decided VIP name colour (null = default).
  final String? nameColor;

  /// The VIP name gradient, when the tier has one (as in the chat).
  final List<String>? nameGradient;

  /// SPEC52 #5 — 'occupied' or 'held' (the occupant lost connection; the mic
  /// is kept for him for up to 5 minutes).
  final String? leaseStatus;
  bool get isHeld => leaseStatus == 'held';
  final String? username;
  final String? avatarUrl;
  final String? avatarFrameUrl; // ✅ NEW

  /// Where THIS frame's inner hole is, per لوحة التحكم. Lets the avatar be
  /// seated exactly on the ring whatever padding or decoration the artwork
  /// carries, instead of guessing a fixed 60% circle.
  final ProductLayout frameLayout;
  final RelationPartner? relationPartner;
  final int level;
  final bool isMuted;
  final bool isLocked;
  final bool forceMuted; // admin force-mute: user cannot unmute themselves
  /// True when the payload carried a forceMuted key (absent = unknown).
  final bool forceMutedKnown;

  /// Platform admin / super admin. Room moderation is never offered against
  /// them ("ولا احد ياخد اجراء ضده").
  final bool isPlatformStaff;
  bool isSpeaking;

  SeatData({
    required this.seatNumber,
    required this.userId,
    this.displayId,
    this.vipLevel = 0,
    this.nameColor,
    this.nameGradient,
    this.leaseStatus,
    required this.username,
    required this.avatarUrl,
    this.avatarFrameUrl, // ✅ NEW
    this.frameLayout = ProductLayout.empty,
    this.relationPartner,
    required this.level,
    required this.isMuted,
    required this.isLocked,
    this.forceMuted = false,
    this.forceMutedKnown = false,
    this.isPlatformStaff = false,
    this.isSpeaking = false,
  });

  factory SeatData.empty(int seatNumber) => SeatData(
    seatNumber: seatNumber,
    userId: null,
    displayId: null,
    vipLevel: 0,
    username: null,
    avatarUrl: null,
    avatarFrameUrl: null, // ✅ NEW
    relationPartner: null,
    level: 0,
    isMuted: true,
    isLocked: false,
    forceMuted: false,
    isSpeaking: false,
  );

  SeatData copyWith({
    int? seatNumber,
    int? userId,
    int? displayId,
    int? vipLevel,
    String? nameColor,
    List<String>? nameGradient,
    String? username,
    String? avatarUrl,
    String? avatarFrameUrl,
    ProductLayout? frameLayout,
    RelationPartner? relationPartner,
    int? level,
    bool? isMuted,
    bool? isLocked,
    bool? forceMuted,
    bool? isPlatformStaff,
    bool? isSpeaking,
  }) {
    return SeatData(
      seatNumber: seatNumber ?? this.seatNumber,
      userId: userId ?? this.userId,
      displayId: displayId ?? this.displayId,
      vipLevel: vipLevel ?? this.vipLevel,
      nameColor: nameColor ?? this.nameColor,
      nameGradient: nameGradient ?? this.nameGradient,
      leaseStatus: leaseStatus,
      username: username ?? this.username,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      avatarFrameUrl: avatarFrameUrl ?? this.avatarFrameUrl,
      frameLayout: frameLayout ?? this.frameLayout,
      relationPartner: relationPartner ?? this.relationPartner,
      level: level ?? this.level,
      isMuted: isMuted ?? this.isMuted,
      isLocked: isLocked ?? this.isLocked,
      forceMuted: forceMuted ?? this.forceMuted,
      isPlatformStaff: isPlatformStaff ?? this.isPlatformStaff,
      isSpeaking: isSpeaking ?? this.isSpeaking,
    );
  }
  factory SeatData.fromJson(Map<String, dynamic> json) {
    int toInt(dynamic v) => v is int ? v : int.tryParse('$v') ?? 0;

    final seatNum = toInt(json['seatNumber'] ?? json['seat_number'] ?? json['number']);
    final rawUserId = (json['userId'] ?? json['user_id']);

    final rawMuted = json['isMuted'] ?? json['muted'];
    final rawLocked = json['isLocked'] ?? json['locked'];

    return SeatData(
      seatNumber: seatNum,
      userId: rawUserId == null ? null : toInt(rawUserId),
      displayId: (json['displayId'] ?? json['display_id'] ?? json['userDisplayId']) == null
          ? null
          : toInt(json['displayId'] ?? json['display_id'] ?? json['userDisplayId']),
      vipLevel: toInt(json['vipLevel'] ?? json['vip_level']),
      nameColor: json['nameColor']?.toString(),
      nameGradient: json['nameGradient'] is List
          ? (json['nameGradient'] as List).map((e) => e.toString()).toList()
          : null,
      leaseStatus: json['status']?.toString(),
      username: (json['username'] ?? json['name'])?.toString(),
      avatarUrl: (json['avatarUrl'] ?? json['avatar_url'])?.toString(),
      avatarFrameUrl: (json['frameImageUrl'] ?? json['avatarFrameUrl'] ?? json['avatar_frame_url'])?.toString(),
      frameLayout: ProductLayout.parse(json['frameMeta'] ?? json['frame_meta']),
      relationPartner: json['relationPartner'] is Map<String, dynamic>
          ? RelationPartner.fromJson(json['relationPartner'] as Map<String, dynamic>)
          : null,
      level: toInt(json['level']),
      isMuted: rawMuted == true || rawMuted?.toString() == 'true',
      isLocked: rawLocked == true || rawLocked?.toString() == 'true',
      forceMuted: (json['forceMuted'] ?? json['force_muted']) == true,
      forceMutedKnown: json.containsKey('forceMuted') || json.containsKey('force_muted'),
      isPlatformStaff: (json['isPlatformStaff'] ?? json['is_platform_staff']) == true,
    );
  }
}

class RelationPartner {
  final int id;
  final String name;
  final String? avatarUrl;

  const RelationPartner({
    required this.id,
    required this.name,
    required this.avatarUrl,
  });

  factory RelationPartner.fromJson(Map<String, dynamic> json) {
    int toInt(dynamic v) => v is int ? v : int.tryParse('$v') ?? 0;

    return RelationPartner(
      id: toInt(json['id']),
      name: (json['name'] ?? '').toString(),
      avatarUrl: json['avatarUrl']?.toString(),
    );
  }
}



class MicQueueState {
  final int roomId;
  final List<int> queueUserIds;
  MicQueueState({required this.roomId, required this.queueUserIds});
}
