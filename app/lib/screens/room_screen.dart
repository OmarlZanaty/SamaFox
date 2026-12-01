import '../widgets/room/room_role_chip.dart';
import '../widgets/room/room_top_supporters.dart';
import '../widgets/room/mic_queue_panel.dart';
import '../l10n/tr.dart';
import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../widgets/room/room_header_glass.dart';
import '../widgets/room/room_info_sheet.dart';
import '../widgets/room/room_cp_top.dart' show CpActivatedPopup;
import '../utils/room_picture.dart';
import '../widgets/room/room_left_rail.dart';
import '../widgets/room/agency_bell.dart';
import '../widgets/room/room_games_host.dart';
import '../widgets/room/room_emoji.dart';
import '../widgets/room/room_game_win_strip.dart';
import '../widgets/room/room_events.dart';
import '../services/effects_prefs.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import '../config/app_config.dart';
import '../models/InventoryItem.dart';
import '../models/room.dart';
import '../providers/auth_provider.dart';
import '../providers/pip_state.dart';
import '../providers/room_controller_provider.dart';
import '../models/user.dart';
import '../providers/room_live_provider.dart';
import '../providers/room_provider.dart';
import '../services/device_tier.dart';
import '../services/memory_guard.dart';
import '../services/dio_client.dart';
import '../services/socket_service.dart';
import '../services/store_service.dart';
import '../services/voice_engine.dart';
import '../services/livekit_voice_engine.dart';
import 'room/pin_dialog.dart';
import 'room/room_widgets.dart';
import '../services/room_audio_keepalive.dart';
import '../widgets/marquee_text.dart';
import 'supporters_board_screen.dart';
import '../services/api_service.dart';
import '../services/audio_controller.dart';
import '../services/active_room.dart';
import '../services/crash_reporter.dart';
import '../services/follow_service.dart';
import '../widgets/online_dot.dart';
import '../widgets/vip_badge.dart';
import '../widgets/mic_perfect_badge.dart';
import '../utils/result.dart' show Result;
import '../utils/storage_service.dart';
import '../widgets/room/_FloatingChatOverlay.dart';
import '../widgets/room/room_gift_announcement_text.dart';
import '../gifts/widgets/lucky_win_banner.dart';
import '../gifts/widgets/broadcast_banner_layer.dart';
import '../widgets/room/entrance_banner_layer.dart';
import '../widgets/room/mic_queue_panel.dart';
import '../widgets/room/music_library_sheet.dart';
import '../widgets/room/music_player_bar.dart';
import '../providers/music_provider.dart';
import '../widgets/room/room_chat_panel.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:samafox/utils/permission_gate.dart';
import '../gifts/services/gift_repository.dart';
import '../gifts/services/gift_socket_service.dart';
import '../gifts/models/gift.dart' show GiftSendEvent;
import '../gifts/widgets/gift_picker_sheet.dart';
import '../widgets/room/room_gift_animation_overlay.dart';
import '../widgets/room/room_sound_settings.dart';
import '../gifts/widgets/video_gift_player.dart' show AsUploadedVideo;
import 'dart:ui';
import 'package:image_picker/image_picker.dart';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import '../repositories/message_repository.dart';
import '../repositories/room_repository.dart';
import '../repositories/user_repository.dart';
import '../utils/country_flag.dart';
import '../utils/result.dart';
import '../widgets/room/seats_grid.dart';
import '../widgets/room/room_seats_chat_layout.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import '../models/room_event.dart';
import '../screens/messages_screen.dart';
import '../screens/challenges_screen.dart';
import '../screens/supporters_board_screen.dart';
import '../screens/wallet_screen.dart';
import 'chat_screen.dart';
import 'games_hub_screen.dart';
import 'package:share_plus/share_plus.dart';
import '../widgets/room_share_sheet.dart';
import '../widgets/FramedAvatar.dart';
import '../widgets/user_trail.dart';
import '../screens/profile_screen.dart'; // adjust path to your project
import '../widgets/cp_relationship.dart';
import '../widgets/app_network_image.dart';
import '../widgets/user_badge.dart';
import '../services/badge_size.dart';
import '../services/audio_route.dart';
import '../services/screen_record_service.dart';

final isAndroid = !kIsWeb && Platform.isAndroid;

enum _RoomImageType { roomImage, background }

class RoomScreen extends ConsumerStatefulWidget {
  final int roomId;
  final int? maxSeats; // ✅ add

  const RoomScreen({Key? key, required this.roomId, this.maxSeats}) : super(key: key);

  @override
  ConsumerState<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends ConsumerState<RoomScreen> with WidgetsBindingObserver {
  late final ApiService _api = ApiService(DioClient.dio);
  late final GiftSocketService _giftSocket = GiftSocketService(SocketService());
  late final GiftRepository _giftRepository = _RoomGiftRepository(_giftSent);
  bool _openingMic = false;
  final GlobalKey _effectsViewportKey = GlobalKey();
  final ValueNotifier<double> _topBarsHeight = ValueNotifier(0);
  final ValueNotifier<double> _foregroundBarsHeight = ValueNotifier(0);
  final ValueNotifier<int> _effectsLayout = ValueNotifier(0);
  final GlobalKey _roomSeatsKey = GlobalKey();
  final Set<String> _seatedCpPairs = {};
  final Queue<List<SeatData>> _cpMicQueue = Queue();
  List<SeatData>? _cpMicPair;
  Timer? _cpMicTimer;
  Timer? _comboTimer;
  int _comboLeft = 0;
  bool _comboSending = false;
  Future<void> Function()? _repeatGift;
  Route<dynamic>? _giftPickerRoute;

  void _detectCpPairs(RoomControllerState state) {
    final seated = {for (final s in state.seats.values) if (s.userId != null) s.userId!: s};
    final pairs = <String, List<SeatData>>{};
    void add(int a, int b) {
      if (a == b || !seated.containsKey(a) || !seated.containsKey(b)) return;
      pairs[a < b ? '$a:$b' : '$b:$a'] = [seated[a]!, seated[b]!];
    }
    for (final seat in seated.values) {
      final partner = seat.relationPartner;
      if (partner != null) add(seat.userId!, partner.id);
    }
    for (final link in state.cpLinks) {
      add(link.userA, link.userB);
    }
    for (final entry in pairs.entries) {
      if (!_seatedCpPairs.contains(entry.key)) _cpMicQueue.add(entry.value);
    }
    _seatedCpPairs..clear()..addAll(pairs.keys);
    if (_cpMicPair == null && _cpMicQueue.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showNextCpPair());
    }
  }

  void _showNextCpPair() {
    if (!mounted || _cpMicPair != null || _cpMicQueue.isEmpty) return;
    setState(() => _cpMicPair = _cpMicQueue.removeFirst());
    _cpMicTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      setState(() => _cpMicPair = null);
      // Give every queued couple its own complete three-second display.
      _showNextCpPair();
    });
  }

  Widget _cpMicCard() => Container(
    width: 300, height: 132,
    margin: const EdgeInsets.symmetric(horizontal: 20),
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(borderRadius: BorderRadius.circular(24)),
    child: Stack(fit: StackFit.expand, children: [
      Image.asset('assets/images/room/cp_mic_up_card.png', fit: BoxFit.fill,
        errorBuilder: (_, __, ___) => Container(
          decoration: const BoxDecoration(gradient: LinearGradient(
            colors: [Color(0xEE842957), Color(0xEE482477)])),
          alignment: Alignment.topCenter,
          child: const Icon(Icons.favorite, color: Colors.pinkAccent, size: 44),
        )),
      Padding(padding: const EdgeInsets.all(16), child: Row(children: [
        for (var i = 0; i < 2; i++) ...[
          if (i == 1) Padding(padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(tr('CP', 'CP'), style: const TextStyle(
              color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold))),
          Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            CircleAvatar(radius: 26,
              backgroundImage: (_cpMicPair![i].avatarUrl ?? '').isNotEmpty
                  ? appImage(_cpMicPair![i].avatarUrl!, 52) : null,
              child: (_cpMicPair![i].avatarUrl ?? '').isEmpty
                  ? const Icon(Icons.person) : null),
            const SizedBox(height: 6),
            Text(_cpMicPair![i].username ?? tr('مستخدم', 'User'),
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white)),
          ])),
        ],
      ])),
    ]),
  );

  Widget _roomArt(String name, Widget fallback) => Image.asset(
    'assets/images/room/$name', width: 26, height: 26, fit: BoxFit.contain,
    errorBuilder: (_, __, ___) => fallback,
  );

  Future<void> _showRoomGiftPicker(BuildContext context, {
    required GiftRepository repository,
    required List<GiftRecipient> recipients,
    int? roomId,
    required int balance,
    required void Function(int) onBalanceChanged,
    List<int> initialRecipientIds = const [],
  }) async {
    await showModalBottomSheet<void>(
      context: context, isScrollControlled: true,
      backgroundColor: const Color(0xFF171024),
      builder: (sheetContext) {
        _giftPickerRoute = ModalRoute.of(sheetContext);
        return SizedBox(height: MediaQuery.sizeOf(sheetContext).height * .5,
          child: GiftPickerSheet(repository: repository, recipients: recipients,
            roomId: roomId, balance: balance, onBalanceChanged: onBalanceChanged,
            initialRecipientIds: initialRecipientIds));
      },
    );
    _giftPickerRoute = null;
  }

  void _giftSent(Future<void> Function() repeat) {
    if (!mounted) return;
    _repeatGift = repeat;
    _restartComboCountdown();
    // Wait until the picker has consumed its successful repository result.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = _giftPickerRoute;
      if (route != null && route.isCurrent) route.navigator?.pop();
    });
  }

  /// Taps on «إرسال مجدداً» waiting for a free sender (client 10/11 22:08:
  /// «كل ضغطة المفروض ترمي… الناس بتضغط 3 أو 4 ضغطات لحد ما ترمي مرة»).
  /// Every tap used to be DROPPED while the previous send was on the network,
  /// and each send also waited for a balance refresh before the next tap
  /// counted. Now every tap is counted and sent, up to [_kComboParallel] at a
  /// time, and the balance is refreshed once when the burst is over.
  int _comboInFlight = 0;
  static const int _kComboParallel = 12;

  /// The 5-second window restarts on every tap, not when the server answers,
  /// so a fast burst never sees the circle vanish under the finger.
  void _restartComboCountdown() {
    _comboTimer?.cancel();
    setState(() => _comboLeft = 5);
    final expires = DateTime.now().add(const Duration(seconds: 5));
    _comboTimer = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      if (!mounted) { timer.cancel(); return; }
      final left = (expires.difference(DateTime.now()).inMilliseconds / 1000).ceil().clamp(0, 5);
      if (left != _comboLeft) setState(() => _comboLeft = left);
      if (left == 0) timer.cancel();
    });
  }

  /// L4: a tap is sent AT ONCE, in parallel with the ones already on the
  /// network. Nothing is queued: lifting the finger leaves no backlog. Only a
  /// flood past [_kComboParallel] in flight is dropped (never deferred).
  void _sendGiftAgain() {
    if (_comboLeft <= 0 || _repeatGift == null) return;
    _restartComboCountdown();
    if (_comboInFlight >= _kComboParallel) return;
    final repeat = _repeatGift;
    if (repeat == null) return;
    _comboInFlight++;
    if (!_comboSending) setState(() => _comboSending = true);
    repeat().catchError((Object e) {
      if (mounted) _showRoomSnack(tr('تعذر إرسال الهدية مجدداً', 'Could not send the gift again'), error: true);
    }).whenComplete(() {
      _comboInFlight--;
      if (!mounted) return;
      if (_comboInFlight <= 0) {
        _comboInFlight = 0;
        setState(() => _comboSending = false);
        ref.read(authStateProvider.notifier).refreshUser();
      }
    });
  }

  Widget _comboCircle() => Semantics(
    button: true, label: tr('إرسال مرة أخرى', 'Send again'),
    child: GestureDetector(behavior: HitTestBehavior.opaque, onTapDown: (_) => _sendGiftAgain(),
      child: SizedBox.square(dimension: 100, child: Stack(alignment: Alignment.center, children: [
        Positioned.fill(child: Image.asset('assets/images/room/gift_combo_ring.png',
          fit: BoxFit.contain, errorBuilder: (_, __, ___) => Container(
            decoration: BoxDecoration(shape: BoxShape.circle, color: const Color(0xDD63279C),
              border: Border.all(color: Colors.amber, width: 3))))),
        Positioned.fill(child: CircularProgressIndicator(value: _comboLeft / 5,
          strokeWidth: 3, color: Colors.amber)),
        Column(mainAxisSize: MainAxisSize.min, children: [
          Text('$_comboLeft', style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900)),
          Text(tr('إرسال مجدداً', 'Send again'), style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
        ]),
      ])),
    ),
  );
  /// WebRTC audio service for voice chat
  /// Mesh or SFU — whichever the server selected. See VoiceEngine.
  late VoiceEngine _audioService;
  /// Track current seat and mute state to detect changes
  int? _currentSeatNumber;
  bool _currentSeatMuted = true;
  final Completer<void> _roomReady = Completer<void>();
  static const double _bottomBarH = 64.0; // 👈 bottom bar height

  /// Android's own navigation bar under the room. The bottom bar adds it
  /// (SafeArea) but everything placed «just above the bar» used fixed
  /// heights, so on phones with the 3-button bar (~48 dp, e.g. Realme C53)
  /// the games/PK rail, the send-again circle and the chat sat ON the bar
  /// (client 10/11 19:49 «الألعاب تحت مربعات الإعدادات… وظابطه في تليفونات تانيه»).
  double get _navInset => MediaQuery.viewPaddingOf(context).bottom;

  /// Artwork for the seat-tap profile card. Bundled as app assets rather than
  /// served from the API: it's one shared design for every card, so there's no
  /// reason to pay a network round-trip (and a loading flicker) per open.
  static const String _profileCardBackground = 'assets/images/profile_card_bg.png';
  static const String _profileCardCrown = 'assets/images/profile_card_crown.png';
  // ===== Admin bottom panel controllers (PERSISTENT) =====
  final TextEditingController _roomImageCtrl = TextEditingController();
  final TextEditingController _bgImageCtrl = TextEditingController();
  StreamSubscription<String>? _socketErrSub;
  // Was the one socket stream this screen subscribed to without keeping the
  // subscription: every room visit left a dead RoomScreen listening, and each
  // join/leave in ANY room then threw `Cannot use "ref" after the widget was
  // disposed` from it — 518 reports in one day, and the screens it kept alive
  // counted towards the memory that got the app killed.
  StreamSubscription<SocketUserEvent>? _userEventSub;
  /// When each user's "joined" line was last added (reconnects repeat it).
  StreamSubscription<Map<String, dynamic>>? _joinDeniedSub;
  bool _pinDialogOpen = false; // guards against stacking PIN dialogs
  final TextEditingController _chatController = TextEditingController();  // Text controller for input
  Timer? _timer;
  final TextEditingController _externalTextController = TextEditingController();
  bool _showAdminPanel = false;
  bool _savingRoomImg = false;
  bool _savingBgImg = false;
  bool _showChatPanel = false; // hidden by default
  final FocusNode _chatFocus = FocusNode();
  bool _keyboardVisible = false;
  final Map<int, GlobalKey> _seatKeys = {};
  final GlobalKey _overlayKey = GlobalKey();
  VideoPlayerController? _seatVideoController;
  bool _showSeatVideo = false;

  final Queue<String> _seatEffectQueue = Queue();
  bool _isPlayingEffect = false;
  String? _activeSeatEffectUrl;
  String? _lastPlayedSeatEffectUrl;
  DateTime? _lastPlayedSeatEffectAt;
  static const Duration _seatEffectDedupWindow = Duration(seconds: 2);

  // A3 — the room's own effects player follows the سماعة toggle as well;
  // registered in initState so gift and entrance sounds cannot stay on the
  // loudspeaker after the user moved the room to the earpiece.
  final AudioPlayer _audioPlayer = AudioPlayer();
  bool _showGlow = false;
  Color _glowColor = Colors.purpleAccent;

  // A2 — true, matching WebRTCAudioService's own default. At `false` the menu
  // showed تقليل الضوضاء as OFF while the capture had it ON, so the switch was
  // wrong before the user ever touched it.
  bool _noiseReduction = true;
  double _volumeLevel = 1.0;

  /// SPEC52 #18 — local room mute (this user's ears only).
  bool _roomMuted = false;

  /// Is the room currently playing music? Lives in the room music provider so
  /// it is the same answer for everybody, not a per-device flag.
  bool get _musicOn => ref.read(roomMusicProvider(widget.roomId)).active;

  /// A11 — mirrors the native service so the menu entry reads correctly.
  bool _isScreenRecording = false;
  bool _screenRecordBusy = false;
  StreamSubscription<Map<String, dynamic>>? _recordingSub;

  int? _activeConversationId;
  int? _activeUserId;
  String? _activeUserName;
  String? _activeAvatar;

  bool _isMinimized = false;

  /// A23 — "الاحتفاظ بالغرفة": this screen was popped in favour of the floating
  /// PiP bubble, and the room's audio must survive it.
  ///
  /// The client's report was that reserving the seat and leaving *looked* right
  /// — the seat stays taken — but *"الصوت بيقطع"*, and the requirement is
  /// *"كأني لم أخرج أبداً"*. The cause was here: PiP pops this route, `dispose`
  /// runs, and it unconditionally tore down the WebRTC session, the mic
  /// foreground service and the audio controller. The bubble itself owns no
  /// audio, so the room went silent every time.
  ///
  /// When this is set, `dispose` leaves every audio resource running; PipOverlay
  /// owns the teardown from then on (on مغادرة), and re-entering the room finds
  /// the session already initialised.
  bool _handedOffToPip = false;

  /// Set while this room is being closed because the user entered ANOTHER one.
  ///
  /// The teardown has already happened in [_closeForRoomSwitch] by the time
  /// `dispose` runs, and the new room owns the audio session from then on, so
  /// dispose must not reach for it a second time.
  bool _leavingForSwitch = false;

  /// One "can't reach some users" notice per room visit.
  bool _unreachableWarned = false;

  /// Cached so the switch teardown still works if it runs after this screen has
  /// been disposed (the PiP bubble path), where `ref` is no longer usable.
  int? _myUserId;

  /// The raw socket handlers THIS screen registered.
  ///
  /// They used to be removed with `off(event)`, which drops every listener the
  /// app has for that event. That is fine when one room screen exists at a
  /// time; it is not fine when entering room B tears down room A, because A's
  /// teardown then silences B's `room_closed`, `kicked_from_room` and friends.
  /// Removing exactly our own handlers makes the order irrelevant.
  final List<MapEntry<String, Function(dynamic)>> _rawSocketHandlers = [];

  void _onRoomSocketEvent(String event, Function(dynamic) handler) {
    _rawSocketHandlers.add(MapEntry(event, handler));
    SocketService().on(event, handler);
  }

  /// Drop every socket binding this screen owns. Safe to call twice.
  void _releaseRoomSocketBindings() {
    for (final h in _rawSocketHandlers) {
      SocketService().off(h.key, h.value);
    }
    _rawSocketHandlers.clear();
    _socketErrSub?.cancel();
    _socketErrSub = null;
    _userEventSub?.cancel();
    _userEventSub = null;
    _roomMsgRejectedSub?.cancel();
    _roomMsgRejectedSub = null;
    _joinDeniedSub?.cancel();
    _joinDeniedSub = null;
    _seatEffectSub?.cancel();
    _seatEffectSub = null;
    MemoryGuard.pressure.removeListener(_dropQueuedEffects);
    _seatInviteSub?.cancel();
    _seatInviteSub = null;
    _seatInviteResultSub?.cancel();
    _seatInviteResultSub = null;
    _giftEarningsSub?.cancel();
    _giftEarningsSub = null;
    unawaited(_giftSocket.dispose());
  }

  Offset _pipOffset = const Offset(20, 100);

  final FocusNode _topChatFocus = FocusNode();
  StreamSubscription? _seatEffectSub;
  StreamSubscription? _seatInviteSub;
  StreamSubscription? _seatInviteResultSub;

  /// Guards against stacking invite dialogs if two invites land together.
  bool _seatInviteDialogOpen = false;

  void _closeChat() {
    if (!_showChatPanel) return;

    _topChatFocus.unfocus();

    setState(() {
      _showChatPanel = false;
    });
  }

  late final RoomSoundSettings _soundSettings;

  void _updateEntryVolume() {
    final controller = _seatVideoController;
    if (controller != null && controller.value.isInitialized) {
      unawaited(controller.setVolume(_soundSettings.entrySoundsOn
          ? AudioRoute.instance.effectiveVolume : 0.0));
    }
  }

  Future<void> _playSeatBackgroundVideo(String videoUrl) async {
    final normalizedUrl = videoUrl.trim();
    if (normalizedUrl.isEmpty) return;
    // SPEC52 #23 — entry effects off for this user: skip the entrance clip.
    if (!EffectsPrefs.instance.entryEffects.value) {
      CrashReporter.breadcrumb('fx entry skipped: switched off on this phone');
      _isPlayingEffect = false;
      return;
    }

    final now = DateTime.now();
    if (_lastPlayedSeatEffectUrl == normalizedUrl &&
        _lastPlayedSeatEffectAt != null &&
        now.difference(_lastPlayedSeatEffectAt!) <= _seatEffectDedupWindow) {
      // Skipped, but the entrances queued behind it must not wait for the next
      // one to arrive.
      if (!_isPlayingEffect) scheduleMicrotask(_tryPlayNextEffect);
      return;
    }

    _lastPlayedSeatEffectUrl = normalizedUrl;
    _lastPlayedSeatEffectAt = now;
    _isPlayingEffect = true;

    _seatVideoController?.dispose();

    _seatVideoController = null;
    VideoPlayerController cachedController;
    try {
      // Too slow to wait for: stream it (the download carries on). Without a
      // limit one stalled download blocked every later entrance.
      final cached = await DefaultCacheManager()
          .getSingleFile(normalizedUrl)
          .timeout(const Duration(seconds: 6));
      cachedController = VideoPlayerController.file(cached);
    } catch (_) {
      cachedController = VideoPlayerController.networkUrl(Uri.parse(normalizedUrl));
    }
    if (!mounted) {
      await cachedController.dispose();
      return;
    }
    _seatVideoController = cachedController;

    try {
      // A decoder that never answers used to leave `_isPlayingEffect` set, and
      // no entrance played again until the room was re-entered.
      await _seatVideoController!.initialize().timeout(const Duration(seconds: 15));
    } catch (e) {
      CrashReporter.event('fx', 'entrance video failed: $normalizedUrl $e', level: 'warn');
      if (!mounted) return;
      // Bad URL or network failure — release the stuck flag so the queue can continue.
      _isPlayingEffect = false;
      _seatVideoController?.dispose();
      _seatVideoController = null;
      _tryPlayNextEffect();
      return;
    }

    await _seatVideoController!.setVolume(AudioRoute.instance.roomMuted.value || !_soundSettings.entrySoundsOn ? 0.0 : AudioRoute.instance.effectiveVolume);

    if (!mounted) {
      _isPlayingEffect = false;
      return;
    }

    setState(() {
      _showSeatVideo = true;
    });

    final controller = _seatVideoController;
    if (controller == null) {
      _isPlayingEffect = false;
      return;
    }

    await Future.delayed(const Duration(milliseconds: 150));
    if (!mounted || controller != _seatVideoController) {
      _isPlayingEffect = false;
      return;
    }

    try {
      await controller.play().timeout(const Duration(seconds: 5));
    } catch (e) {
      CrashReporter.event('fx', 'entrance video play failed: $normalizedUrl $e', level: 'warn');
    }

    // Some decoders report no duration; do not blink the clip away.
    final length = controller.value.duration;
    await Future.delayed(length <= Duration.zero
        ? const Duration(seconds: 5)
        : length > const Duration(seconds: 60)
            ? const Duration(seconds: 60)
            : length);
    if (controller.value.hasError) {
      CrashReporter.event('fx',
          'entrance video decode failed: $normalizedUrl ${controller.value.errorDescription}',
          level: 'warn');
    }

    if (!mounted) return;

    setState(() {
      _showSeatVideo = false;
    });

    // Release the decoder now, not when the next effect or the room exit comes
    // round: a finished 1080x1920 entrance clip otherwise keeps its decoder and
    // frame buffers (graphics memory) for as long as the user stays.
    //
    // But not in this frame: the setState above only SCHEDULES the frame that
    // drops the VideoPlayer, so disposing here released the decoder and its
    // texture while the raster thread could still be drawing them. 1.0.46 did
    // exactly that, and an OPPO A15 (Android 10) started dying silently ~13 s
    // after entering a room — the length of its owner's own entrance clip —
    // most times she entered (05/10). Release it once the frame without it is
    // out, with a margin for the raster thread.
    if (identical(_seatVideoController, controller)) {
      _seatVideoController = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Future<void>.delayed(const Duration(milliseconds: 500), controller.dispose);
      });
    }

    await Future.delayed(const Duration(milliseconds: 400));

    _isPlayingEffect = false;

    await Future.delayed(const Duration(milliseconds: 300));

    _tryPlayNextEffect();
  }

  bool _keyboardWasOpen = false;

  @override
  void didChangeMetrics() {
    final kb = WidgetsBinding.instance.platformDispatcher.views.first.viewInsets.bottom;
    final isOpen = kb > 0;

    // detect transition ONLY
    if (_keyboardWasOpen && !isOpen) {
      if (_showChatPanel && mounted) {
        setState(() {
          _showChatPanel = false;
        });
      }
    }

    _keyboardWasOpen = isOpen;
  }

  Offset _getSeatPosition(int seatNumber) {
    final key = _seatKeys[seatNumber];

    if (key == null || key.currentContext == null) {
      final size = MediaQuery.of(context).size;
      return Offset(size.width / 2, size.height / 2);
    }

    final seatBox = key.currentContext!.findRenderObject() as RenderBox?;
    final overlayBox = _overlayKey.currentContext?.findRenderObject() as RenderBox?;

    if (seatBox == null || overlayBox == null) {
      final size = MediaQuery.of(context).size;
      return Offset(size.width / 2, size.height / 2);
    }

    final seatCenter = seatBox.localToGlobal(
      seatBox.size.center(Offset.zero),
    );

    return overlayBox.globalToLocal(seatCenter);
  }

  /// Resolves a user's screen position for the gift flight overlay.
  /// If the user is seated, returns their seat centre in overlay coordinates;
  /// otherwise returns the centre of the screen.
  Offset _getSeatPositionByUser(int userId) {
    final seatNumber = _getSeatOfUser(userId);
    if (seatNumber != null) return _getSeatPosition(seatNumber);
    final size = MediaQuery.of(context).size;
    return Offset(size.width / 2, size.height / 2);
  }

  int? _getSeatOfUser(int? userId) {
    if (userId == null) return null;

    final state = ref.read(roomControllerProvider(widget.roomId));

    for (final seat in state.seats.values) {
      if (seat.userId != null &&
          seat.userId.toString() == userId.toString()) {
        return seat.seatNumber;
      }
    }

    return null;
  }

  Future<bool> _ensureMicPermission() async {
    final status = await PermissionGate.request(Permission.microphone);
    return status.isGranted;
  }

  void _dropQueuedEffects() => _seatEffectQueue.clear();

  void _tryPlayNextEffect() {
    if (_isPlayingEffect) return;
    if (_seatEffectQueue.isEmpty) return;

    final videoUrl = _seatEffectQueue.removeFirst();

    _playSeatBackgroundVideo(videoUrl);
  }


  Future<void> _loadActiveItems() async {
    final token = await StorageService.getAccessToken();
    if (token == null || token.isEmpty) {
      debugPrint('INVENTORY ERROR: No token available');
      return;
    }
    try {
      final items = await StoreService().getInventory(token);

      debugPrint('SELECTED TYPE: seat_effect');
      debugPrint('ITEM TYPES: ${items.map((e) => e.type).toList()}');

      InventoryItem? activeSeatEffect;
      try {
        activeSeatEffect = items.firstWhere(
              (e) => e.type == "seat_effect" && e.isActive,
        );
      } catch (_) {
        activeSeatEffect = null;
      }

      if (activeSeatEffect != null) {
        _activeSeatEffectUrl = activeSeatEffect.fileUrl;
      }
    } catch (e) {
      debugPrint('INVENTORY ERROR: $e');
    }
  }

  void _openSeatCountDialog(BuildContext context) {
    int selected = ref.read(roomControllerProvider(widget.roomId)).seatCount;

    final options = [5, 10, 15, 20, 24];

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Container(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
              decoration: const BoxDecoration(
                color: Color(0xFF2A1655),
                borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [

                  // 🔘 handle
                  Container(
                    width: 50,
                    height: 5,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),

                  const SizedBox(height: 20),

                  Text(
                    tr("تحويل نمط مقعد الميكروفون", "Change mic seat layout"),
                    style: TextStyle(color: Colors.white, fontSize: 18),
                  ),

                  const SizedBox(height: 6),

                  Text(
                    tr("وضع الغرفة الصوتية", "Voice room mode"),
                    style: TextStyle(color: Colors.white54, fontSize: 13),
                  ),

                  const SizedBox(height: 20),

                  // ✅ GRID
                  GridView.builder(
                    shrinkWrap: true,
                    itemCount: options.length,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 14,
                      crossAxisSpacing: 14,
                      childAspectRatio: 0.9,
                    ),
                    itemBuilder: (_, i) {
                      final value = options[i];
                      final isSelected = selected == value;

                      return GestureDetector(
                        onTap: () {
                          setModalState(() {
                            selected = value;
                          });
                        },
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: isSelected
                                  ? Colors.deepPurpleAccent
                                  : Colors.white24,
                              width: 2,
                            ),
                            color: Colors.white.withOpacity(0.05),
                          ),
                          child: Stack(
                            children: [

                              // ✔ check
                              if (isSelected)
                                const Positioned(
                                  top: 6,
                                  right: 6,
                                  child: CircleAvatar(
                                    radius: 10,
                                    backgroundColor: Colors.deepPurpleAccent,
                                    child: Icon(Icons.check, size: 14, color: Colors.white),
                                  ),
                                ),

                              // 🔘 dots preview
                              Center(
                                child: Wrap(
                                  spacing: 4,
                                  runSpacing: 4,
                                  children: List.generate(
                                    value,
                                        (_) => Container(
                                      width: 6,
                                      height: 6,
                                      decoration: const BoxDecoration(
                                        color: Colors.white38,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  ),
                                ),
                              ),

                              // label
                              Positioned(
                                bottom: 8,
                                left: 0,
                                right: 0,
                                child: Text(
                                  tr("مايك $value", "Mic $value"),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),

                  const SizedBox(height: 20),

                  // ✅ confirm button
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.deepPurple,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                      onPressed: () {
                        Navigator.pop(context);
                        _updateSeatCount(selected);
                      },
                      child: Text(
                        tr("تأكيد", "Confirm"),
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _showRoomSnack(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error ? Colors.redAccent : null,
      ),
    );
  }

  bool _isVideoAssetUrl(String url) {
    final value = url.trim().toLowerCase();
    return value.endsWith('.mp4') ||
        value.endsWith('.mov') ||
        value.endsWith('.webm') ||
        value.endsWith('.m4v') ||
        value.endsWith('.mkv');
  }

  Future<void> _handleFollowFromRoom(int targetUserId) async {
    final myUserId = ref.read(authStateProvider).user?.id;
    if (myUserId == null) {
      _showRoomSnack(tr('يجب تسجيل الدخول أولاً', "Please log in first"), error: true);
      return;
    }
    if (targetUserId == myUserId) {
      _showRoomSnack(tr('لا يمكنك متابعة نفسك', "You cannot follow yourself"), error: true);
      return;
    }

    try {
      final status = await FollowService.getFollowStatus(targetUserId);
      if (status == 'following' || status == 'mutual') {
        _showRoomSnack(tr('أنت تتابع هذا المستخدم بالفعل', "You already follow this user"));
        return;
      }
      if (status == 'pending_sent') {
        _showRoomSnack(tr('تم إرسال طلب المتابعة مسبقاً', "Follow request already sent"));
        return;
      }
      if (status == 'blocked') {
        _showRoomSnack(tr('لا يمكن إرسال طلب متابعة لهذا المستخدم', "Cannot send a follow request to this user"), error: true);
        return;
      }

      await FollowService.sendFollowRequest(targetUserId);
      _showRoomSnack(tr('تم إرسال طلب المتابعة', "Follow request sent"));
    } on DioException catch (e) {
      final data = e.response?.data;
      final msg = data is Map ? (data['message']?.toString() ?? tr('تعذر إرسال طلب المتابعة', "Could not send follow request")) : tr('تعذر إرسال طلب المتابعة', "Could not send follow request");
      _showRoomSnack(msg, error: true);
    } catch (_) {
      _showRoomSnack(tr('تعذر إرسال طلب المتابعة', "Could not send follow request"), error: true);
    }
  }

  Future<void> _refreshRoomData() async {
    await ref.read(roomsProvider.notifier).loadRooms();
    await ref.read(roomControllerProvider(widget.roomId).notifier).loadRoomDetails();
  }

  Future<int?> _mySeatNumber() async {
    final me = ref.read(authStateProvider).user?.id;
    if (me == null) return null;

    final state = ref.read(roomControllerProvider(widget.roomId));
    for (final seat in state.seats.values) {
      if (seat.userId == me) return seat.seatNumber;
    }
    return null;
  }

  Future<void> _updateSeatCount(int count) async {
    final safe = count.clamp(1, 24);
    final roomCtrl = ref.read(roomControllerProvider(widget.roomId).notifier);

    roomCtrl.setSeatCountLocal(safe);
    SocketService().setSeatCount(roomId: widget.roomId, seatCount: safe);

    try {
      final result = await _api.updateMaxSeats({
        'roomId': widget.roomId,
        'room_id': widget.roomId,
        'maxSeats': safe,
        'max_seats': safe,
        'seatCount': safe,
        'seat_count': safe,
      });
      if (!result.success) {
        SocketService().emit('init_room_seats', {'roomId': widget.roomId});
        _showRoomSnack(result.message.trim().isNotEmpty ? result.message
            : tr('تعذر تغيير عدد المايكات', 'Could not change mic count'), error: true);
        return;
      }

      await _refreshRoomData();
      _showRoomSnack(tr('تم تحديث عدد الميكروفونات إلى $safe', "Mic count updated to $safe"));
    } catch (e) {
      final data = e is DioException ? e.response?.data : null;
      final message = data is Map
          ? (data['error'] is String && (data['error'] as String).trim().isNotEmpty
              ? data['error'] : data['message']) : null;
      SocketService().emit('init_room_seats', {'roomId': widget.roomId});
      _showRoomSnack(message is String && message.trim().isNotEmpty
          ? message : tr('تعذر تغيير عدد المايكات', 'Could not change mic count'), error: true);
    }
  }

  Future<void> _toggleRoomLock() async {
    final room = ref.read(roomsProvider).findById(widget.roomId);
    final currentlyLocked = room?.isRoomLocked ?? false;

    // Already locked → open the room to everyone (clears the PIN server-side).
    if (currentlyLocked) {
      try {
        await _api.toggleRoomLock({
          'roomId': widget.roomId,
          'room_id': widget.roomId,
          'locked': false,
          'isLocked': false,
          'isPublic': true,
        });
        await _refreshRoomData();
        _showRoomSnack(tr('تم فتح الغرفة للجميع', "Room opened to everyone"));
      } catch (e) {
        _showRoomSnack(tr('تعذر فتح الغرفة: $e', "Could not open room: $e"), error: true);
      }
      return;
    }

    // Not locked → ask the admin for a 5-digit PIN (suggest a random one).
    final suggested =
        (10000 + (DateTime.now().microsecondsSinceEpoch % 90000)).toString();
    final code = await _askFiveDigitCode(
      title: tr('قفل الغرفة برمز سري', "Lock room with a PIN"),
      hint: tr('لن يدخل أحد الغرفة إلا بهذا الرقم المكوّن من 5 أرقام', "Only people with this 5-digit code can enter"),
      confirmLabel: tr('قفل الغرفة', "Lock room"),
      initial: suggested,
    );
    if (code == null) return; // cancelled

    try {
      await _api.toggleRoomLock({
        'roomId': widget.roomId,
        'room_id': widget.roomId,
        'locked': true,
        'isLocked': true,
        'isPublic': false,
        'accessCode': code,
        'code': code,
      });
      await _refreshRoomData();
      _showRoomSnack(tr('تم قفل الغرفة 🔒 الرمز السري: $code', "Room locked 🔒 PIN: $code"));
    } catch (e) {
      _showRoomSnack(tr('تعذر قفل الغرفة: $e', "Could not lock room: $e"), error: true);
    }
  }

  /// Shown when the server denies entry to a locked room: prompt for the PIN
  /// and re-join. Cancelling leaves the room.
  Future<void> _promptRoomAccessCode({bool canHiddenBypass = false, bool wrongCode = false}) async {
    if (_pinDialogOpen) return;
    _pinDialogOpen = true;
    try {
      // الدخول المخفي + غرفة مغلقة: the server said this user may be let in
      // without the PIN (HIDDEN_MODE granted and on, and the room allows it).
      // Ask first; the server checks everything again when the answer lands.
      if (canHiddenBypass) {
        final yes = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => Directionality(
            textDirection: TextDirection.rtl,
            child: AlertDialog(
              title: Text(tr('غرفة مقفلة 🔒', "Locked room 🔒")),
              content: Text(tr('الغرفة مغلقة، هل تريد الدخول بدون كلمة مرور؟', "The room is locked. Enter without a password?")),
              actions: [
                TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr('لا', "No"))),
                FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(tr('نعم', "Yes"))),
              ],
            ),
          ),
        );
        if (!mounted) return;
        if (yes == true) {
          await ref.read(roomControllerProvider(widget.roomId).notifier).rejoinHidden();
        } else {
          Navigator.of(context).maybePop(); // "لا" → cancel the entry
        }
        return;
      }
      final code = await _askFiveDigitCode(
        title: tr('غرفة مقفلة 🔒', "Locked room 🔒"),
        hint: wrongCode ? tr('الرمز غير صحيح — أدخل الرمز المكوّن من 5 أرقام', "Incorrect code — enter the 5-digit code") : tr('أدخل الرمز السري المكوّن من 5 أرقام للدخول', "Enter the 5-digit PIN to join"),
        confirmLabel: tr('دخول', "Enter"),
      );
      if (!mounted) return;
      if (code == null) {
        Navigator.of(context).maybePop(); // user declined → leave room
        return;
      }
      await ref
          .read(roomControllerProvider(widget.roomId).notifier)
          .rejoinWithCode(code);
    } finally {
      _pinDialogOpen = false;
    }
  }

  /// Reusable 5-digit numeric PIN dialog. Returns the digits, or null if cancelled.
  /// Delegates to [PinDialog], which owns its own controller so it is disposed
  /// only once the dialog route is fully gone (avoids "used after disposed").
  Future<String?> _askFiveDigitCode({
    required String title,
    required String hint,
    required String confirmLabel,
    String? initial,
  }) {
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PinDialog(
        title: title,
        hint: hint,
        confirmLabel: confirmLabel,
        initial: initial,
      ),
    );
  }

  /// Appoint a user as room supervisor (Step 11): admin powers, but the server
  /// blocks them from acting on admins/owner.
  Future<void> _appointSupervisor(int? userId) async {
    if (userId == null) return;
    try {
      await _api.addRoomAdmin({
        'roomId': widget.roomId,
        'room_id': widget.roomId,
        'userId': userId,
        'user_id': userId,
        'role': 'supervisor',
      });
      _showRoomSnack(tr('تم تعيين المستخدم مشرفًا للغرفة', "User appointed as room moderator"));
    } catch (e) {
      _showRoomSnack(tr('تعذر التعيين: $e', "Could not appoint moderator: $e"), error: true);
    }
  }

  /// Block/unblock a user from taking a mic seat (Step 10).
  /// Admin options for an EMPTY seat: lock/unlock and mute/unmute the seat.
  void _showEmptySeatAdminSheet(BuildContext context, int seatNumber, {int? myCurrentSeat}) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) {
        final st = ref.read(roomControllerProvider(widget.roomId));
        final isLocked = st.lockedSeats.contains(seatNumber);
        final isMuted = st.mutedSeats.contains(seatNumber);
        final notifier = ref.read(roomControllerProvider(widget.roomId).notifier);
        return Container(
          decoration: const BoxDecoration(
            color: Color(0xFF1A0E3E),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 40, height: 4,
                    decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                  const SizedBox(height: 8),
                  Text(tr('المقعد رقم $seatNumber', "Seat $seatNumber"),
                    style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  _adminSeatOption(
                    label: isMuted ? tr('فك كتم المقعد', "Unmute seat") : tr('كتم المقعد', "Mute seat"),
                    icon: isMuted ? Icons.mic : Icons.mic_off,
                    color: Colors.orangeAccent,
                    onTap: () {
                      Navigator.pop(context);
                      notifier.toggleSeatMute(seatNumber: seatNumber, muted: !isMuted);
                      _showRoomSnack(isMuted ? tr('تم فك كتم المقعد $seatNumber', "Seat $seatNumber unmuted") : tr('تم كتم المقعد $seatNumber', "Seat $seatNumber muted"));
                    },
                  ),
                  _adminSeatOption(
                    label: isLocked ? tr('فك قفل المقعد', "Unlock seat") : tr('قفل المقعد', "Lock seat"),
                    icon: isLocked ? Icons.lock_open : Icons.lock,
                    color: Colors.lightBlueAccent,
                    onTap: () {
                      Navigator.pop(context);
                      notifier.toggleSeatLock(seatNumber: seatNumber, locked: !isLocked);
                      _showRoomSnack(isLocked ? tr('تم فك قفل المقعد $seatNumber', "Seat $seatNumber unlocked") : tr('تم قفل المقعد $seatNumber', "Seat $seatNumber locked"));
                    },
                  ),
                  _adminSeatOption(
                    label: tr('الجلوس على هذا المقعد', "Take this seat"),
                    icon: Icons.event_seat,
                    color: Colors.greenAccent,
                    onTap: () {
                      Navigator.pop(context);
                      ref.read(roomControllerProvider(widget.roomId).notifier)
                          .takeSeat(seatNumber: seatNumber);
                    },
                  ),
                  // If the admin is already seated, let them MOVE to this seat.
                  if (myCurrentSeat != null && myCurrentSeat != seatNumber)
                    _adminSeatOption(
                      label: tr('الانتقال إلى هذا المقعد', "Move to this seat"),
                      icon: Icons.swap_horiz,
                      color: Colors.tealAccent,
                      onTap: () {
                        Navigator.pop(context);
                        ref.read(roomControllerProvider(widget.roomId).notifier)
                            .moveSeat(fromSeat: myCurrentSeat, toSeat: seatNumber);
                      },
                    ),
                  // #12: invite an audience member onto this seat.
                  _adminSeatOption(
                    label: tr('دعوة إلى المقعد', "Invite to seat"),
                    icon: Icons.person_add_alt_1,
                    color: Colors.pinkAccent,
                    onTap: () {
                      Navigator.pop(context);
                      _showInviteToSeatSheet(seatNumber);
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// An admin invited me onto a mic. Show "فلان دعاك إلى مايك (رقم N)" with
  /// قبول / رفض — the server only seats me if I accept.
  Future<void> _onSeatInvite(Map<String, dynamic> data) async {
    if (!mounted || _seatInviteDialogOpen) return;

    final rid = data['roomId'];
    if (rid != null && rid != widget.roomId) return;

    final inviteId = data['inviteId']?.toString();
    final seatNumber = data['seatNumber'];
    if (inviteId == null || seatNumber == null) return;

    final fromUsername = (data['fromUsername'] ?? tr('مشرف', "Moderator")).toString();

    _seatInviteDialogOpen = true;
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF1A0E3E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(tr('دعوة إلى المايك', "Mic invitation"),
              style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
          content: Text(
            tr('$fromUsername دعاك إلى مايك (رقم $seatNumber)', "$fromUsername invited you to mic $seatNumber"),
            style: const TextStyle(color: Colors.white70, fontSize: 15),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: Text(tr('رفض', "Decline"), style: TextStyle(color: Colors.white54)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.pinkAccent),
              onPressed: () => Navigator.pop(dctx, true),
              child: Text(tr('قبول', "Accept"), style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
    _seatInviteDialogOpen = false;

    SocketService().respondToSeatInvite(inviteId: inviteId, accept: accepted == true);
    if (mounted && accepted == true) {
      _showRoomSnack(tr('تم صعودك إلى المايك $seatNumber', "You joined mic $seatNumber"));
    }
  }

  /// #12: pick an audience user (in the room, not on a mic) to invite to [seatNumber].
  void _showInviteToSeatSheet(int seatNumber) {
    // Ask for a fresh roster as the sheet opens. The body watches the provider
    // so a `room_users` answer arriving a moment later still fills the list
    // while the sheet is on screen.
    SocketService().requestRoomUsers(widget.roomId);
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1A0E3E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Consumer(
            builder: (ctx, sheetRef, _) {
              final st = sheetRef.watch(roomControllerProvider(widget.roomId));
              final seatedIds = st.seats.values.map((s) => s.userId).whereType<int>().toSet();
              final audience =
                  st.onlineUsers.values.where((u) => !seatedIds.contains(u.id)).toList();
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(tr('دعوة إلى المقعد $seatNumber', "Invite to seat $seatNumber"),
                        style: const TextStyle(
                            color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                  if (audience.isEmpty)
                    Padding(
                      padding: EdgeInsets.all(20),
                      child: Text(tr('لا يوجد أشخاص في الغرفة لدعوتهم', "No one in the room to invite"),
                          style: TextStyle(color: Colors.white54)),
                    )
                  else
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        children: audience.map((u) => ListTile(
                          leading: CircleAvatar(
                            backgroundColor: const Color(0xFF3D2B7A),
                            child: Text(u.name.isNotEmpty ? u.name[0].toUpperCase() : '?',
                                style: const TextStyle(color: Colors.white)),
                          ),
                          title: Text(u.name.isNotEmpty ? u.name : 'User #${u.id}',
                              style: const TextStyle(color: Colors.white)),
                          trailing: const Icon(Icons.person_add, color: Colors.pinkAccent),
                          onTap: () {
                            Navigator.pop(sctx);
                            ref.read(roomControllerProvider(widget.roomId).notifier)
                                .inviteToSeat(seatNumber: seatNumber, targetUserId: u.id);
                            _showRoomSnack(
                                tr('تم إرسال دعوة المايك إلى ${u.name} — في انتظار الرد', "Mic invitation sent to ${u.name} — awaiting a reply"));
                          },
                        )).toList(),
                      ),
                    ),
                  const SizedBox(height: 8),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// Admin moderation list: users currently muted / seat-blocked / banned,
  /// each with a button to lift that sanction.
  Future<void> _showModerationSheet(BuildContext context) async {
    Future<List<Map<String, dynamic>>> fetch() async {
      final res = await DioClient.dio.get('/room-admin/${widget.roomId}/moderated');
      final list = (res.data is Map) ? (res.data['data'] as List? ?? const []) : const [];
      return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    }

    await showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) {
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            return Container(
              decoration: const BoxDecoration(
                color: Color(0xFF1A0E3E),
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              ),
              constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(width: 40, height: 4, alignment: Alignment.center,
                        decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                      const SizedBox(height: 12),
                      Text(tr('قائمة الإجراءات (كتم / منع مقعد / طرد)', "Actions (mute / seat ban / kick)"),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 12),
                      Flexible(
                        child: FutureBuilder<List<Map<String, dynamic>>>(
                          future: fetch(),
                          builder: (c, snap) {
                            if (snap.connectionState != ConnectionState.done) {
                              return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
                            }
                            final rows = snap.data ?? const [];
                            if (rows.isEmpty) {
                              return Padding(padding: EdgeInsets.all(24),
                                child: Text(tr('لا يوجد مستخدمون عليهم إجراءات حالياً', "No users with active restrictions"),
                                  textAlign: TextAlign.center, style: TextStyle(color: Colors.white54)));
                            }
                            return ListView(
                              shrinkWrap: true,
                              children: rows.map((u) => _moderatedRow(ctx, u, setSheet)).toList(),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _moderatedRow(BuildContext ctx, Map<String, dynamic> u, void Function(void Function()) setSheet) {
    final userId = (u['userId'] as num?)?.toInt();
    final chips = <Widget>[];
    Widget chip(String label, Color color) => Container(
      margin: const EdgeInsets.only(left: 6, top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: color.withOpacity(0.2), borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color)),
      child: Text(label, style: TextStyle(color: color, fontSize: 11)),
    );
    if (u['forceMuted'] == true) chips.add(chip(tr('مكتوم', "Muted"), Colors.orangeAccent));
    if (u['seatBlocked'] == true) chips.add(chip(tr('ممنوع من المقعد', "Banned from seats"), Colors.deepOrangeAccent));
    if (u['banned'] == true) chips.add(chip(tr('مطرود', "Kicked"), Colors.redAccent));

    Future<void> lift(Future<void> Function() action) async {
      try { await action(); setSheet(() {}); } catch (e) { _showRoomSnack(tr('تعذر: $e', "Failed: $e"), error: true); }
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: Colors.white.withOpacity(0.05), borderRadius: BorderRadius.circular(12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            CircleAvatar(radius: 18,
              backgroundImage: (u['avatarUrl'] ?? '').toString().isNotEmpty ? appImage(u['avatarUrl'], 36) : null,
              child: (u['avatarUrl'] ?? '').toString().isEmpty ? const Icon(Icons.person, size: 18) : null),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${u['name'] ?? ''}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              Text('#${u['displayId'] ?? userId}', style: const TextStyle(color: Colors.white54, fontSize: 12)),
            ])),
            Wrap(children: chips),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            if (u['forceMuted'] == true)
              _liftBtn(tr('فك الكتم', "Unmute"), () => lift(() => _forceMute(userId, false))),
            if (u['seatBlocked'] == true)
              _liftBtn(tr('فك منع المقعد', "Lift seat ban"), () => lift(() => _setSeatBlock(userId, false))),
            if (u['banned'] == true)
              _liftBtn(tr('فك الطرد', "Lift room ban"), () => lift(() => DioClient.dio.post('/room-admin/unban',
                data: {'roomId': widget.roomId, 'userId': userId}))),
          ]),
        ],
      ),
    );
  }

  Widget _liftBtn(String label, VoidCallback onTap) => Padding(
    padding: const EdgeInsets.only(left: 8),
    child: ElevatedButton(
      onPressed: onTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF6B4CE6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        minimumSize: Size.zero,
      ),
      child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 12)),
    ),
  );

  /// Admin force-mute (Step 10): mutes the target's mic; they cannot unmute
  /// themselves until an admin lifts it. Backend emits seat_mute_changed.
  Future<void> _forceMute(int? userId, bool muted) async {
    if (userId == null) return;
    try {
      await DioClient.dio.post('/room-admin/mute', data: {
        'roomId': widget.roomId,
        'userId': userId,
        'isMuted': muted,
      });
      _showRoomSnack(muted ? tr('تم كتم المستخدم (لا يمكنه فتح المايك)', "User muted (cannot turn on mic)") : tr('تم رفع الكتم عن المستخدم', "User unmuted"));
    } catch (e) {
      _showRoomSnack(tr('تعذر تنفيذ الإجراء: $e', "Could not complete action: $e"), error: true);
    }
  }

  Future<void> _setSeatBlock(int? userId, bool blocked) async {
    if (userId == null) return;
    try {
      await DioClient.dio.post('/room-admin/seat-block', data: {
        'roomId': widget.roomId,
        'userId': userId,
        'blocked': blocked,
      });
      _showRoomSnack(blocked
          ? tr('تم منع المستخدم من الجلوس على المايك', "User banned from mic seats")
          : tr('تم رفع المنع عن المستخدم', "User ban lifted"));
    } catch (e) {
      _showRoomSnack(tr('تعذر تنفيذ الإجراء: $e', "Could not complete action: $e"), error: true);
    }
  }

  Widget _kickDurationTile(BuildContext ctx, String label, int minutes) {
    return ListTile(
      leading: const Icon(Icons.timer_outlined, color: Colors.redAccent),
      title: Text(label, style: const TextStyle(color: Colors.white)),
      onTap: () => Navigator.pop(ctx, minutes),
    );
  }

  /// Kick a user with a chosen duration (0 = permanent) (Step 10).
  Future<void> _promptKickUser(int? userId) async {
    if (userId == null) return;
    final minutes = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: const Color(0xFF1E1E2E),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.all(14),
                child: Text(tr('مدة الطرد من الغرفة', "Room ban duration"),
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold)),
              ),
              _kickDurationTile(ctx, tr('5 دقائق', "5 minutes"), 5),
              _kickDurationTile(ctx, tr('ساعة', "One hour"), 60),
              _kickDurationTile(ctx, tr('يوم كامل', "One day"), 1440),
              _kickDurationTile(ctx, tr('طرد دائم', "Permanent ban"), 0),
            ],
          ),
        ),
      ),
    );
    if (minutes == null) return;
    try {
      await _api.kickUser({
        'roomId': widget.roomId,
        'room_id': widget.roomId,
        'userId': userId,
        'user_id': userId,
        'minutes': minutes,
      });
      _showRoomSnack(minutes == 0
          ? tr('تم طرد المستخدم نهائيًا', "User permanently banned")
          : tr('تم طرد المستخدم لمدة محددة', "User temporarily banned"));
    } catch (e) {
      _showRoomSnack(tr('تعذر الطرد: $e', "Could not ban user: $e"), error: true);
    }
  }

  /// Am I platform staff (admin or super admin)? Distinct from being a room
  /// owner/supervisor — the two grant different powers.
  bool get _iAmPlatformAdmin {
    final me = ref.read(authStateProvider).user;
    return (me?.userIsAdmin ?? false) || (me?.userIsSuperAdmin ?? false);
  }

  /// True when this seat belongs to platform staff, who are immune to every
  /// moderation action offered in the room ("ولا احد ياخد اجراء ضده").
  ///
  /// The flag rides on the seat itself, straight from the same user row the
  /// server already reads to build the seat. The server refuses staff bans
  /// independently, so a stale seat can only cost a refused call, never an
  /// executed one.
  bool _isPlatformStaff(SeatData seat) {
    if (seat.userId == null) return false;
    final me = ref.read(authStateProvider).user;
    if (me?.id == seat.userId) return false; // my own card isn't a target
    return seat.isPlatformStaff;
  }

  /// Platform ban straight from the seat card — "الأدمن يضغط على مايك المستخدم
  /// ويأخذ إجراء حظر". The durations are tiered exactly as the owner asked:
  ///   • admin       → يوم / يومين / 3 أيام
  ///   • super admin → يوم / شهر / أبدي
  /// The server enforces the same split, so a tampered client gains nothing,
  /// and it refuses a ban aimed at another admin (staff immunity).
  Future<void> _promptBanUser(int? userId, String name) async {
    if (userId == null) return;
    final me = ref.read(authStateProvider).user;
    final isSuper = me?.userIsSuperAdmin ?? false;
    if (!(me?.userIsAdmin ?? false)) return;

    final options = isSuper
        ? [(tr('يوم', "Day"), '1d'), (tr('شهر', "Month"), '1m'), (tr('حظر أبدي', "Permanent ban"), 'permanent')]
        : [(tr('يوم', "Day"), '1d'), (tr('يومان', "Two days"), '2d'), (tr('3 أيام', "3 days"), '3d')];

    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF1E1E2E),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Text(tr('حظر $name من التطبيق', "Ban $name from the app"),
                    style: const TextStyle(
                        color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
              ),
              for (final o in options)
                ListTile(
                  leading: const Icon(Icons.gavel, color: Colors.redAccent),
                  title: Text(o.$1, style: const TextStyle(color: Colors.white)),
                  onTap: () => Navigator.pop(ctx, o.$2),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (choice == null) return;

    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF1F1247),
          title: Text(tr('سبب الحظر', "Ban reason"), style: TextStyle(color: Colors.white)),
          content: TextField(
            controller: reasonCtrl,
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              hintText: tr('مثال: إساءة في الغرفة', "Example: abuse in the room"),
              hintStyle: TextStyle(color: Colors.white38),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dctx, false), child: Text(tr('إلغاء', "Cancel"))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () => Navigator.pop(dctx, true),
              child: Text(tr('حظر', "Ban")),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;

    try {
      await DioClient.dio.patch('/admin/users/$userId/ban', data: {
        'isBanned': true,
        'duration': choice,
        'reason': reasonCtrl.text.trim().isEmpty ? 'مخالفة' : reasonCtrl.text.trim(),
      });
      _showRoomSnack(tr('تم حظر $name', "$name banned"));
    } catch (e) {
      final msg = e is DioException && e.response?.data is Map
          ? (e.response!.data['message']?.toString() ?? tr('تعذر الحظر', "Could not ban user"))
          : tr('تعذر الحظر', "Could not ban user");
      _showRoomSnack(msg, error: true);
    }
  }

  /// Tapping the room (its picture or its name). A room admin gets the edit
  /// dialog as before; a SUPER ADMIN gets a sheet that also offers إغلاق
  /// الغرفة, which is the "يضغط على الغرفة يظهر له إغلاق الغرفة" rule.
  // ── SPEC52 #13: Leave / Retain ─────────────────────────────────────────
  /// Keep the room (the existing PiP/retain handoff): audio stays, the user
  /// stays in the room and on his mic, the screen closes.
  void _retainRoom() {
    if (!mounted) return;
    final state = ref.read(roomControllerProvider(widget.roomId));
    // Set BEFORE the pop: dispose runs synchronously from it and reads this
    // to keep the audio alive.
    _handedOffToPip = true;
    ref.read(pipProvider.notifier).activate(
          roomId: widget.roomId,
          roomName: ref.read(roomsProvider).findById(widget.roomId)?.name,
          roomImageUrl: state.roomImageUrl,
        );
    Navigator.of(context).pop();
  }

  Future<void> _confirmExit() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF2A1655),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(tr('ماذا تريد أن تفعل؟', "What would you like to do?"),
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          content: Text(tr('الاحتفاظ يُبقيك في الغرفة وعلى المايك وتستمر في سماع الصوت.', "Staying keeps you in the room and on the mic, with audio playing."),
              style: TextStyle(color: Colors.white70, fontSize: 13)),
          actionsAlignment: MainAxisAlignment.spaceBetween,
          actions: [
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: () => Navigator.pop(ctx, 'leave'),
              icon: const Icon(Icons.logout, color: Colors.white, size: 18),
              label: Text(tr('مغادرة', "Leave"), style: TextStyle(color: Colors.white)),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF7C4DFF),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: () => Navigator.pop(ctx, 'keep'),
              icon: const Icon(Icons.picture_in_picture_alt, color: Colors.white, size: 18),
              label: Text(tr('احتفاظ', "Stay"), style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (choice == 'leave') Navigator.of(context).pop(); // full leave (dispose cleans up)
    if (choice == 'keep') _retainRoom();
  }

  // ── SPEC52 #18: local room mute ─────────────────────────────────────────
  Future<void> _toggleRoomMute() async {
    final next = !_roomMuted;
    setState(() => _roomMuted = next);
    await AudioRoute.instance.setRoomMuted(next);
    // Remote voice only — never the microphone or toggle_mute. New speakers
    // inherit it: the engine applies its remote volume to every track it
    // subscribes to.
    await VoiceEngine.instance.setRemoteVolume(next ? 0 : _volumeLevel);
    if (_seatVideoController != null) {
      await _seatVideoController!.setVolume(next || !_soundSettings.entrySoundsOn ? 0 : _volumeLevel);
    }
    _showRoomSnack(next ? tr('تم كتم صوت الغرفة لديك فقط', "Room muted for you only") : tr('تم إلغاء كتم صوت الغرفة', "Room unmuted"));
  }

  // ── SPEC52 #15: room info for everyone ──────────────────────────────────
  Future<void> _openRoomInfo() async {
    final me = ref.read(authStateProvider).user;
    final isSuper = me?.userIsSuperAdmin ?? false;
    final state = ref.read(roomControllerProvider(widget.roomId));
    final room = ref.read(roomsProvider).findById(widget.roomId);
    final myId = me?.id;
    final canEdit = myId != null && (myId == state.ownerId || state.adminIds.contains(myId) || isSuper);
    final owner = room?.owner;
    final ownerDid = owner?.publicDisplayId;
    final used = state.seats.values.where((x) => x.userId != null).length;
    final total = state.seatCount > 0 ? state.seatCount : state.seats.length;
    await RoomInfoSheet.show(
      context,
      RoomInfoSheet(
        imageUrl: state.roomImageUrl ?? room?.coverImageUrl,
        name: (room?.name ?? '').trim().isNotEmpty ? room!.name.trim() : 'Room #${widget.roomId}',
        roomIdLabel: 'ID: ${ownerDid != null && ownerDid != 0 ? ownerDid : widget.roomId}',
        ownerName: owner?.name,
        ownerAvatarUrl: owner?.avatarUrl,
        ownerIdLabel: ownerDid != null && ownerDid != 0 ? 'ID: $ownerDid' : null,
        usersCount: state.membersCount,
        usedSeats: used,
        totalSeats: total,
        onOwnerTap: owner == null
            ? null
            : () {
                Navigator.pop(context);
                showUserProfileCard(
                  userId: owner.id,
                  username: owner.name,
                  level: owner.level,
                  vipLevel: owner.vipLevel,
                  displayId: owner.displayId,
                  avatarUrl: owner.avatarUrl,
                );
              },
        onEdit: canEdit
            ? () {
                Navigator.pop(context);
                _showEditRoomDialog();
              }
            : null,
        onClose: isSuper
            ? () {
                Navigator.pop(context);
                _promptCloseRoom();
              }
            : null,
      ),
    );
  }

  Future<void> _onRoomHeaderTap() async {
    final me = ref.read(authStateProvider).user;
    final isSuper = me?.userIsSuperAdmin ?? false;
    final state = ref.read(roomControllerProvider(widget.roomId));
    final myId = me?.id;
    final canEdit = myId != null && (myId == state.ownerId || state.adminIds.contains(myId) || isSuper);

    if (!isSuper) {
      if (canEdit) _showEditRoomDialog();
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1F1247),
      builder: (sctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (canEdit)
                ListTile(
                  leading: const Icon(Icons.edit, color: Colors.white),
                  title: Text(tr('تعديل الغرفة', "Edit room"), style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(sctx);
                    _showEditRoomDialog();
                  },
                ),
              ListTile(
                leading: const Icon(Icons.lock, color: Colors.redAccent),
                title: Text(tr('إغلاق الغرفة', "Close room"), style: TextStyle(color: Colors.redAccent)),
                subtitle: Text(tr('يخرج الجميع ولا تُفتح إلا من لوحة التحكم', "Everyone leaves; only management can reopen it"),
                    style: TextStyle(color: Colors.white54, fontSize: 12)),
                onTap: () {
                  Navigator.pop(sctx);
                  _promptCloseRoom();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Super admin only: close the room from inside it. Everyone is thrown out
  /// immediately and it can only be reopened from the dashboard.
  Future<void> _promptCloseRoom() async {
    final me = ref.read(authStateProvider).user;
    if (!(me?.userIsSuperAdmin ?? false)) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF1F1247),
          title: Text(tr('إغلاق الغرفة', "Close room"), style: TextStyle(color: Colors.white)),
          content: Text(
            tr('سيخرج جميع الموجودين فوراً ولن تُفتح الغرفة إلا من لوحة التحكم. متابعة؟', "Everyone will leave immediately. The room can only be reopened from the dashboard. Continue?"),
            style: TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dctx, false), child: Text(tr('إلغاء', "Cancel"))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () => Navigator.pop(dctx, true),
              child: Text(tr('إغلاق', "Close")),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;

    try {
      await DioClient.dio.post('/room-admin/close-room', data: {'roomId': widget.roomId});
      _showRoomSnack(tr('تم إغلاق الغرفة', "Room closed"));
    } catch (e) {
      final msg = e is DioException && e.response?.data is Map
          ? (e.response!.data['error']?.toString() ?? tr('تعذر إغلاق الغرفة', "Could not close room"))
          : tr('تعذر إغلاق الغرفة', "Could not close room");
      _showRoomSnack(msg, error: true);
    }
  }

  Future<void> _clearRoomChat() async {
    try {
      await _api.clearChat({
        'roomId': widget.roomId,
        'room_id': widget.roomId,
      });

      ref.read(roomControllerProvider(widget.roomId).notifier).clearMessages();
      _showRoomSnack(tr('تم حذف دردشة الغرفة', "Room chat deleted"));
    } catch (e) {
      _showRoomSnack(tr('تعذر حذف دردشة الغرفة: $e', "Could not delete room chat: $e"), error: true);
    }
  }

  Future<List<RoomMember>> _loadRoomMembers() async {
    final fresh = await RoomRepository().getRoomById(widget.roomId);
    if (fresh.isSuccess && fresh.data != null) {
      return fresh.data!.roomMembers;
    }
    final cached = ref.read(roomsProvider).findById(widget.roomId);
    return cached?.roomMembers ?? const <RoomMember>[];
  }

  Future<void> _toggleAdminForMember({
    required RoomMember member,
    required bool makeAdmin,
  }) async {
    final targetId = member.userId_ ?? member.user?.id;
    if (targetId == null) return;

    try {
      if (makeAdmin) {
        await _api.addRoomAdmin({
          'roomId': widget.roomId,
          'room_id': widget.roomId,
          'userId': targetId,
          'user_id': targetId,
        });
      } else {
        await _api.removeRoomAdmin({
          'roomId': widget.roomId,
          'room_id': widget.roomId,
          'userId': targetId,
          'user_id': targetId,
        });
      }

      await _refreshRoomData();
      _showRoomSnack(makeAdmin ? tr('تمت إضافة مسؤول جديد', "New admin added") : tr('تمت إزالة المسؤول', "Admin removed"));
    } catch (e) {
      _showRoomSnack(tr('تعذر تحديث المسؤولين: $e', "Could not update admins: $e"), error: true);
    }
  }

  void _openManageAdminsDialog(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) {
        return SafeArea(
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
            decoration: const BoxDecoration(
              color: Color(0xFF2A1655),
              borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
            ),
            child: FutureBuilder<List<RoomMember>>(
              future: _loadRoomMembers(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Padding(
                    padding: EdgeInsets.all(40),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }

                final members = snapshot.data ?? const <RoomMember>[];
                if (members.isEmpty) {
                  return Padding(
                    padding: EdgeInsets.all(30),
                    child: Text(
                      tr('لا يوجد أعضاء متاحون حالياً', "No members available right now"),
                      style: TextStyle(color: Colors.white70),
                    ),
                  );
                }

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 50,
                      height: 5,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        tr('مسؤولو الغرفة', "Room admins"),
                        style: TextStyle(color: Colors.white, fontSize: 18),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: members.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final member = members[index];
                          final targetId = member.userId_ ?? member.user?.id ?? 0;
                          final displayName = member.user?.name ?? member.name ?? 'User #$targetId';
                          final role = (member.role ?? 'member').toLowerCase();
                          final isOwnerRole = role == 'owner';
                          final isAdminRole = role == 'admin' || isOwnerRole;

                          return Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white10,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: Row(
                              children: [
                                CircleAvatar(
                                  backgroundImage: member.user?.avatarUrl != null
                                      ? appImage(member.user!.avatarUrl!, 40)
                                      : null,
                                  child: member.user?.avatarUrl == null
                                      ? const Icon(Icons.person, color: Colors.white)
                                      : null,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        displayName,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        isOwnerRole ? tr('مالك الغرفة', "Room owner") : (isAdminRole ? tr('مسؤول', "Admin") : tr('عضو', "Member")),
                                        style: TextStyle(
                                          color: isOwnerRole
                                              ? Colors.amber
                                              : (isAdminRole ? Colors.lightBlueAccent : Colors.white60),
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (!isOwnerRole)
                                  Switch.adaptive(
                                    value: isAdminRole,
                                    onChanged: (value) async {
                                      Navigator.pop(context);
                                      await _toggleAdminForMember(
                                        member: member,
                                        makeAdmin: value,
                                      );
                                    },
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Future<List<Map<String, dynamic>>> _loadBanEntries() async {
    final result = await _api.getBanList(widget.roomId);
    if (result is List) {
      return result.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    }
    if (result is Map && result['data'] is List) {
      return (result['data'] as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    }
    return const <Map<String, dynamic>>[];
  }

  Future<void> _unbanUser(Map<String, dynamic> entry) async {
    final targetId = entry['userId'] ?? entry['user_id'] ?? entry['id'];
    if (targetId == null) return;

    try {
      await _api.unbanUser({
        'roomId': widget.roomId,
        'room_id': widget.roomId,
        'userId': targetId,
        'user_id': targetId,
      });
      _showRoomSnack(tr('تم إلغاء حظر المستخدم', "User unbanned"));
      await _refreshRoomData();
    } catch (e) {
      _showRoomSnack(tr('تعذر إلغاء الحظر: $e', "Could not unban user: $e"), error: true);
    }
  }

  void _openBanListDialog(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) {
        return SafeArea(
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
            decoration: const BoxDecoration(
              color: Color(0xFF2A1655),
              borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
            ),
            child: FutureBuilder<List<Map<String, dynamic>>>(
              future: _loadBanEntries(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Padding(
                    padding: EdgeInsets.all(40),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }

                final entries = snapshot.data ?? const <Map<String, dynamic>>[];
                if (entries.isEmpty) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 50,
                        height: 5,
                        decoration: BoxDecoration(
                          color: Colors.white24,
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        tr('قائمة الحظر', "Ban list"),
                        style: TextStyle(color: Colors.white, fontSize: 18),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        tr('لا يوجد مستخدمون محظورون حالياً', "No banned users right now"),
                        style: TextStyle(color: Colors.white70),
                      ),
                    ],
                  );
                }

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 50,
                      height: 5,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        tr('قائمة الحظر', "Ban list"),
                        style: TextStyle(color: Colors.white, fontSize: 18),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: entries.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final entry = entries[index];
                          final name = entry['username'] ??
                              entry['name'] ??
                              entry['user']?['name'] ??
                              'User';
                          final reason = entry['reason']?.toString();

                          return Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white10,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: Row(
                              children: [
                                const CircleAvatar(
                                  backgroundColor: Colors.redAccent,
                                  child: Icon(Icons.block, color: Colors.white),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '$name',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      if (reason != null && reason.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          reason,
                                          style: const TextStyle(color: Colors.white60, fontSize: 12),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                TextButton(
                                  onPressed: () async {
                                    Navigator.pop(context);
                                    await _unbanUser(entry);
                                  },
                                  child: Text(tr('إلغاء الحظر', "Unban")),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Future<List<InventoryItem>> _loadInventory() async {
    final token = await StorageService.getAccessToken();
    if (token == null || token.isEmpty) return const <InventoryItem>[];
    return StoreService().getInventory(token);
  }

  Future<void> _activateInventoryItem(InventoryItem item) async {
    final token = await StorageService.getAccessToken();
    if (token == null || token.isEmpty) {
      _showRoomSnack(tr('يجب تسجيل الدخول أولاً', "Please log in first"), error: true);
      return;
    }

    try {
      await StoreService().activateItem(token, item.id);
      await _loadActiveItems();
      _showRoomSnack(tr('تم تفعيل ${item.name}', "${item.name} activated"));
    } catch (e) {
      _showRoomSnack(tr('تعذر تفعيل ${item.name}: $e', "Could not activate ${item.name}: $e"), error: true);
    }
  }

  void _openBackpackSheet(BuildContext context, {String? typeFilter}) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) {
        return SafeArea(
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
            decoration: const BoxDecoration(
              color: Color(0xFF2A1655),
              borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
            ),
            child: FutureBuilder<List<InventoryItem>>(
              future: _loadInventory(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Padding(
                    padding: EdgeInsets.all(40),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }

                var items = snapshot.data ?? const <InventoryItem>[];
                if (typeFilter != null) {
                  items = items.where((item) => item.type == typeFilter).toList();
                }

                if (items.isEmpty) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 50,
                        height: 5,
                        decoration: BoxDecoration(
                          color: Colors.white24,
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        typeFilter == null ? tr('حقيبة الظهر', "Bag") : tr('غلاف الميكروفون', "Mic cover"),
                        style: const TextStyle(color: Colors.white, fontSize: 18),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        tr('لا توجد عناصر متاحة', "No items available"),
                        style: TextStyle(color: Colors.white70),
                      ),
                    ],
                  );
                }

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 50,
                      height: 5,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        typeFilter == null ? tr('حقيبة الظهر', "Bag") : tr('غلاف الميكروفون', "Mic cover"),
                        style: const TextStyle(color: Colors.white, fontSize: 18),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final item = items[index];
                          return Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white10,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: item.isActive ? Colors.greenAccent : Colors.white24),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 52,
                                  height: 52,
                                  decoration: BoxDecoration(
                                    color: Colors.white10,
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: item.previewUrl.isNotEmpty && !_isVideoAssetUrl(item.previewUrl)
                                      ? ClipRRect(
                                          borderRadius: BorderRadius.circular(14),
                                          child: AppNetworkImage(
                                            item.previewUrl,
                                            fit: BoxFit.cover,
                                            errorBuilder: (_, __, ___) => const Icon(
                                              Icons.inventory_2,
                                              color: Colors.white70,
                                            ),
                                          ),
                                        )
                                      : item.previewUrl.isNotEmpty && _isVideoAssetUrl(item.previewUrl)
                                          ? const Column(
                                              mainAxisAlignment: MainAxisAlignment.center,
                                              children: [
                                                Icon(
                                                  Icons.play_circle_fill_rounded,
                                                  color: Colors.white70,
                                                  size: 24,
                                                ),
                                                SizedBox(height: 2),
                                                Text(
                                                  'VIDEO',
                                                  style: TextStyle(
                                                    color: Colors.white54,
                                                    fontSize: 9,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ],
                                            )
                                      : const Icon(Icons.inventory_2, color: Colors.white70),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.name,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        item.type,
                                        style: const TextStyle(color: Colors.white60, fontSize: 12),
                                      ),
                                    ],
                                  ),
                                ),
                                TextButton(
                                  onPressed: item.isActive
                                      ? null
                                      : () async {
                                          Navigator.pop(context);
                                          await _activateInventoryItem(item);
                                        },
                                  child: Text(item.isActive ? tr('مفعّل', "Active") : tr('تفعيل', "Activate")),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  void _openEventsCenter(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) {
        return SafeArea(
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
            decoration: const BoxDecoration(
              color: Color(0xFF2A1655),
              borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 50,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
                const SizedBox(height: 18),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    tr('مركز الفعاليات', "Events"),
                    style: TextStyle(color: Colors.white, fontSize: 18),
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    roomMenuItem(Icons.emoji_events, tr('التحديات', "Challenges"), Colors.amber, () {
                      Navigator.pop(context);
                      Navigator.push(
                        this.context,
                        MaterialPageRoute(builder: (_) => const ChallengesScreen()),
                      );
                    }),
                    roomMenuItem(Icons.sports_esports, tr('الألعاب', "Games"), Colors.greenAccent, () {
                      Navigator.pop(context);
                      Navigator.push(
                        this.context,
                        MaterialPageRoute(builder: (_) => const GamesHubScreen()),
                      );
                    }),
                    // Room cup: the top 20 supporters OF THIS ROOM — not the
                    // app-wide board, and not the old placeholder list.
                    roomMenuItem(Icons.emoji_events, tr('كأس الغرفة', "Room cup"), Colors.lightBlueAccent, () {
                      Navigator.pop(context);
                      Navigator.push(
                        this.context,
                        MaterialPageRoute(
                          builder: (_) => SupportersBoardScreen(roomId: widget.roomId),
                        ),
                      );
                    }),
                    roomMenuItem(Icons.account_balance_wallet, tr('المحفظة', "Wallet"), Colors.orangeAccent, () {
                      Navigator.pop(context);
                      Navigator.push(
                        this.context,
                        MaterialPageRoute(builder: (_) => const WalletScreen()),
                      );
                    }),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Owner + room admins may start/stop what the room hears. Everyone else can
  /// still open the sheet to manage their own uploads.
  bool _canControlMusic() {
    final userId = ref.read(authStateProvider).user?.id;
    if (userId == null) return false;
    final state = ref.read(roomControllerProvider(widget.roomId));
    final room = ref.read(roomsProvider).findById(widget.roomId);
    final restOwnerId = room?.ownerId ?? room?.owner?.id ?? 0;
    return userId == state.ownerId ||
        state.adminIds.contains(userId) ||
        userId == restOwnerId;
  }

  /// "موسيقى": upload from the phone, play in the room, manage your songs.
  /// Replaces the old on/off switch, which only flipped a flag and never
  /// played anything ("الموسيقى غير فعّالة").
  void _openMusicSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => MusicLibrarySheet(
        roomId: widget.roomId,
        canControl: _canControlMusic(),
      ),
    );
  }

  /// A2 — this used to flip a local bool and show a toast. Noise suppression
  /// was hardcoded ON at capture, so the switch did nothing in either position
  /// while telling the user it had taken effect. It is a real capture
  /// constraint now; the service re-acquires the mic and swaps the new track
  /// into every peer, so the room hears no gap.
  Future<void> _toggleNoiseReduction() async {
    final next = !_noiseReduction;
    setState(() => _noiseReduction = next);
    try {
      await _audioService.setNoiseSuppression(next);
    } catch (e) {
      debugPrint('[room] noise suppression toggle failed: $e');
      if (!mounted) return;
      // Put the switch back rather than leave it lying about the audio.
      setState(() => _noiseReduction = !next);
      _showRoomSnack(tr('تعذّر تغيير تقليل الضوضاء', "Could not change noise reduction"));
      return;
    }
    if (!mounted) return;
    _showRoomSnack(
      next ? tr('تم تفعيل تقليل الضوضاء', "Noise reduction enabled") : tr('تم إيقاف تقليل الضوضاء', "Noise reduction disabled"),
    );
  }

  void _openVolumeDialog(BuildContext context) {
    double tempVolume = _volumeLevel;

    showDialog(
      context: context,
      builder: (_) {
        return AlertDialog(
          backgroundColor: const Color(0xFF2A1655),
          title: Text(tr('مستوى الصوت', "Volume"), style: TextStyle(color: Colors.white)),
          content: StatefulBuilder(
            builder: (context, setModalState) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Slider(
                    value: tempVolume,
                    min: 0,
                    max: 1,
                    divisions: 10,
                    label: '${(tempVolume * 100).round()}%',
                    onChanged: (value) {
                      setModalState(() => tempVolume = value);
                    },
                  ),
                  Text(
                    '${(tempVolume * 100).round()}%',
                    style: const TextStyle(color: Colors.white70),
                  ),
                ],
              );
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('إلغاء', "Cancel")),
            ),
            ElevatedButton(
              onPressed: () async {
                setState(() => _volumeLevel = tempVolume);
                // A3 — "ومؤشر الصوت يتحكم في كل الأصوات". This used to set the
                // room's effects player, the seat clip and the voice, and stop
                // there: a user who dragged it to zero to quiet the room still
                // had a game firing cues over the top at full volume. Games
                // register their players with AudioRoute, so setting it there
                // reaches every one of them — and it is remembered, so the
                // level survives a restart instead of springing back to full.
                await AudioRoute.instance.setMasterVolume(tempVolume);
                if (_seatVideoController != null) {
                  await _seatVideoController!.setVolume(_soundSettings.entrySoundsOn && !AudioRoute.instance.roomMuted.value ? tempVolume : 0.0);
                }
                // A24 — the room VOICE is what the user is actually turning
                // down. Without this the slider only ever touched effects and
                // the seat clip, so dragging it to 0 left everyone still
                // audible: "مؤشر الصوت لما أنزله للصفر مش بيقفل".
                await VoiceEngine.instance.setRemoteVolume(tempVolume);
                if (mounted) Navigator.pop(context);
                _showRoomSnack(
                  tempVolume == 0 ? tr('تم كتم صوت الغرفة', "Room muted") : tr('تم تحديث مستوى الصوت', "Volume updated"),
                );
              },
              child: Text(tr('حفظ', "Save")),
            ),
          ],
        );
      },
    );
  }

  /// A12 — إعدادات الغرفة.
  ///
  /// Holds exactly the room-management controls that used to be printed open in
  /// the main menu. The client asked for the room cup to take that spot and for
  /// these to move one level down ("تحط كأس الروم مكان إجراءات الغرفة، وتنقل
  /// إجراءات الغرفة جوه إعدادات الغرفة"), so this is a relocation and not a
  /// redesign — the widgets below are the originals, unchanged.
  void _openRoomSettingsSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1A0E3E),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [

                  // =======================
                  // 🛠 ADMIN
                  // =======================
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      tr("إدارة الغرفة", "Room management"),
                      style: TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ),

                  const SizedBox(height: 16),

                  // 🔥 ROW 1
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      Consumer(builder: (ctx, wref, _) {
                        final locked = wref
                                .watch(roomsProvider)
                                .findById(widget.roomId)
                                ?.isRoomLocked ??
                            false;
                        return roomMenuItem(
                          locked ? Icons.lock_open : Icons.lock,
                          locked ? tr("فتح الغرفة", "Open room") : tr("قفل الغرفة", "Lock room"),
                          Colors.white70,
                          () {
                            Navigator.pop(context);
                            _toggleRoomLock();
                          },
                        );
                      }),
                      roomMenuItem(Icons.admin_panel_settings, tr("مسؤول الغرفة", "Room admin"), Colors.white70, () {
                        Navigator.pop(context);
                        _openManageAdminsDialog(this.context);
                      }),
                    ],
                  ),

                  const SizedBox(height: 14),

                  // 🔥 ROW 2
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      roomMenuItem(Icons.bar_chart, tr("نمط الميكروفون", "Mic layout"), Colors.white70, () {
                        Navigator.pop(context);
                        _openSeatCountDialog(this.context);
                      }),
                      roomMenuItem(Icons.image, tr("خلفية الغرفة", "Room background"), Colors.white70, () {
                        Navigator.pop(context);
                        _openBackgroundChooser();
                      }),
                    ],
                  ),

                  const SizedBox(height: 14),

                  // 🔥 ROW 3
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      roomMenuItem(Icons.block, tr("قائمة الحظر", "Ban list"), Colors.white70, () {
                        Navigator.pop(context);
                        _openBanListDialog(this.context);
                      }),
                      roomMenuItem(Icons.delete_outline, tr("حذف الدردشة", "Delete chat"), Colors.redAccent, () {
                        Navigator.pop(context);
                        _clearRoomChat();
                      }),
                    ],
                  ),

                  const SizedBox(height: 22),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Native completion is reported after the MP4 becomes visible in Gallery.
  Future<void> _toggleScreenRecording() async {
    if (_screenRecordBusy) return;
    _screenRecordBusy = true;
    final svc = ScreenRecordService.instance;
    try {
      if (_isScreenRecording) {
        await svc.stop();
        // A11 — some devices hand the mic back in a state WebRTC does not
        // notice (fallback capture path); re-assert the seat's mic state.
        try {
          if (_audioService.isMicMuted) {
            await _audioService.muteAudio();
          } else {
            await _audioService.unmuteAudio();
          }
        } catch (e) {
          debugPrint('[ScreenRecord] mic re-assert failed: $e');
        }
        return;
      }
      final started = await svc.start();
      if (!mounted) { if (started) await svc.stop(); return; }
      if (started) {
        setState(() => _isScreenRecording = true);
        _showRoomSnack(tr('بدأ تسجيل الشاشة', "Screen recording started"));
      }
    } finally { _screenRecordBusy = false; }
  }

  /// A3 — flip between loudspeaker and earpiece for EVERYTHING: the room's
  /// voice stream and the game sound effects both, which is the client's
  /// "لما أفعّل السماعة كل صوت يخرج منها ... صوت الغرفة وصوت الألعاب".
  ///
  /// `setSpeakerphoneOn` records the choice in AudioRoute and re-applies it to
  /// every registered game player, so a game already open follows immediately.
  Future<void> _toggleSpeaker() async {
    final next = !AudioRoute.instance.speakerOn;
    await _audioService.setSpeakerphoneOn(next);
    // A3 — and remember it. The choice used to live only in memory, so a user
    // who picked the earpiece came back after a restart on loudspeaker.
    await AudioRoute.instance.setSpeaker(next);
    if (!mounted) return;
    setState(() {});
    _showRoomSnack(next ? tr('تم التحويل إلى السماعة الخارجية', "Switched to speaker") : tr('تم التحويل إلى سماعة الأذن', "Switched to earpiece"));
  }

  Future<void> _openSoundEffectsDialog(BuildContext context) async {
    await _soundSettings.refresh();
    if (!mounted) return;
    final state = ref.read(roomControllerProvider(widget.roomId));
    final me = ref.read(authStateProvider).user?.id;
    final canModerate = me != null && (state.ownerId == me || state.adminIds.contains(me));
    bool? muteGifts;
    bool? muteEntrance;

    showDialog(
      context: context,
      builder: (_) {
        return AnimatedBuilder(
          animation: _soundSettings,
          builder: (context, _) => AlertDialog(
          backgroundColor: const Color(0xFF2A1655),
          title: Text(tr('المؤثرات الصوتية', "Sound effects"), style: TextStyle(color: Colors.white)),
          content: StatefulBuilder(
            builder: (context, setModalState) {
              return SingleChildScrollView(child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // SPEC52 #23 — personal display switches (this phone only),
                  // applied immediately.
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(tr('لي فقط', "Only me"), style: TextStyle(color: Colors.white54, fontSize: 12)),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: EffectsPrefs.instance.giftEffects,
                    builder: (_, on, __) => SwitchListTile.adaptive(
                      value: on,
                      onChanged: (v) => EffectsPrefs.instance.setGiftEffects(v),
                      title: Text(tr('تأثيرات الهدايا', "Gift effects"), style: TextStyle(color: Colors.white)),
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: EffectsPrefs.instance.entryEffects,
                    builder: (_, on, __) => SwitchListTile.adaptive(
                      value: on,
                      onChanged: (v) => EffectsPrefs.instance.setEntryEffects(v),
                      title: Text(tr('تأثيرات الدخول', "Entrance effects"), style: TextStyle(color: Colors.white)),
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: EffectsPrefs.instance.giftSoundsOn,
                    builder: (_, on, __) => SwitchListTile.adaptive(
                      value: on,
                      onChanged: EffectsPrefs.instance.setGiftSounds,
                      title: Text(tr('أصوات الهدايا', 'Gift sounds'), style: const TextStyle(color: Colors.white)),
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: EffectsPrefs.instance.entrySoundsOn,
                    builder: (_, on, __) => SwitchListTile.adaptive(
                      value: on,
                      onChanged: EffectsPrefs.instance.setEntrySounds,
                      title: Text(tr('أصوات الدخول', 'Entrance sounds'), style: const TextStyle(color: Colors.white)),
                    ),
                  ),
                  if (canModerate) ...[
                  const Divider(color: Colors.white24),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(tr('للغرفة كلها (للمشرف)', 'Whole room (moderator)'), style: TextStyle(color: Colors.white54, fontSize: 12)),
                  ),
                  SwitchListTile.adaptive(
                    value: !(muteGifts ?? _soundSettings.muteGiftSounds),
                    onChanged: (value) => setModalState(() => muteGifts = !value),
                    title: Text(tr('أصوات الهدايا', "Gift sounds"), style: TextStyle(color: Colors.white)),
                  ),
                  SwitchListTile.adaptive(
                    value: !(muteEntrance ?? _soundSettings.muteEntranceSounds),
                    onChanged: (value) => setModalState(() => muteEntrance = !value),
                    title: Text(tr('أصوات الدخول', "Entrance sounds"), style: TextStyle(color: Colors.white)),
                  ),
                  ],
                  // #17-18: the coin-counter reset moved to its own item in the
                  // main room menu (next to "حذف الدردشة") — it doesn't belong
                  // under Sound Effects, which is why the owner couldn't find it.
                ],
              ));
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('إغلاق', 'Close')),
            ),
            if (canModerate) ElevatedButton(
              onPressed: () async {
                try {
                  final giftsMuted = muteGifts ?? _soundSettings.muteGiftSounds;
                  final entranceMuted = muteEntrance ?? _soundSettings.muteEntranceSounds;
                  await _api.toggleSoundSettings({
                    'roomId': widget.roomId,
                    'room_id': widget.roomId,
                    'muteGiftSounds': giftsMuted,
                    'mute_gift_sounds': giftsMuted,
                    'muteEntranceSounds': entranceMuted,
                    'mute_entrance_sounds': entranceMuted,
                  });
                  _soundSettings.update(giftsMuted: giftsMuted, entranceMuted: entranceMuted);
                  if (mounted) Navigator.pop(context);
                  _showRoomSnack(tr('تم حفظ إعدادات المؤثرات الصوتية', "Sound effect settings saved"));
                } catch (e) {
                  if (mounted) Navigator.pop(context);
                  _showRoomSnack(tr('تعذر حفظ الإعدادات: $e', "Could not save settings: $e"), error: true);
                }
              },
              child: Text(tr('حفظ للغرفة كلها', 'Save for whole room')),
            ),
          ],
        ));
      },
    );
  }

  Future<void> _toggleMicFromMenu() async {
    final seatNumber = await _mySeatNumber();
    if (seatNumber == null) {
      if (_audioReady) {
        final enableMic = _audioService.isMicMuted;
        await AudioController.instance.setMicEnabled(enableMic);
        await _audioService.toggleMute();
        _showRoomSnack(_audioService.isMicMuted ? tr('تم كتم الميكروفون', "Mic muted") : tr('تم فتح الميكروفون', "Mic unmuted"));
      } else {
        _showRoomSnack(tr('يجب الصعود إلى مقعد أولاً', "Take a seat first"), error: true);
      }
      return;
    }

    final state = ref.read(roomControllerProvider(widget.roomId));
    final seat = state.seats[seatNumber];
    if (seat == null) return;

    // Step 10: admin force-mute (per-user) or seat-mute (per-seat) — block self-unmute.
    final seatMuted = state.mutedSeats.contains(seatNumber);
    if (seat.forceMuted || seatMuted) {
      await AudioController.instance.setMicEnabled(false);
      if (_audioReady) await _audioService.muteAudio();
      _showRoomSnack(tr('هذا المقعد مكتوم من المشرف، لا يمكنك فتح المايك', "This seat was muted by a moderator. You cannot turn on the mic"), error: true);
      return;
    }

    ref.read(roomControllerProvider(widget.roomId).notifier).toggleMute(
      seatNumber: seatNumber,
      isMuted: !seat.isMuted,
      targetUserId: seat.userId,
    );
  }


  void _openAudioSettingsDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (_) {
        return AlertDialog(
          backgroundColor: const Color(0xFF2A1655),
          title: Text(tr('إعدادات الصوت', "Audio settings"), style: TextStyle(color: Colors.white)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(
                  _musicOn ? Icons.music_note : Icons.music_off,
                  color: Colors.white70,
                ),
                title: Text(tr('موسيقى الغرفة', "Room music"), style: TextStyle(color: Colors.white)),
                trailing: const Icon(Icons.chevron_left, color: Colors.white38),
                onTap: () {
                  Navigator.pop(context);
                  _openMusicSheet();
                },
              ),
              ListTile(
                leading: Icon(
                  _noiseReduction ? Icons.hearing : Icons.hearing_disabled,
                  color: Colors.white70,
                ),
                title: Text(tr('تقليل الضوضاء', "Noise reduction"), style: TextStyle(color: Colors.white)),
                trailing: Switch.adaptive(
                  value: _noiseReduction,
                  onChanged: (_) {
                    Navigator.pop(context);
                    _toggleNoiseReduction();
                  },
                ),
              ),
              ListTile(
                leading: const Icon(Icons.volume_up, color: Colors.white70),
                title: Text(tr('مستوى الصوت', "Volume"), style: TextStyle(color: Colors.white)),
                subtitle: Text(
                  '${(_volumeLevel * 100).round()}%',
                  style: const TextStyle(color: Colors.white60),
                ),
                onTap: () {
                  Navigator.pop(context);
                  _openVolumeDialog(this.context);
                },
              ),
              ListTile(
                leading: Icon(
                  _audioService.isMicMuted ? Icons.mic_off : Icons.mic,
                  color: Colors.white70,
                ),
                title: Text(tr('الميكروفون', "Microphone"), style: TextStyle(color: Colors.white)),
                onTap: () async {
                  Navigator.pop(context);
                  await _toggleMicFromMenu();
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('إغلاق', "Close")),
            ),
          ],
        );
      },
    );
  }

  void _shareRoom() {
    RoomShareSheet.show(context, widget.roomId);
  }

  void _openReportDialog(BuildContext context) {
    final controller = TextEditingController();

    showDialog(
      context: context,
      builder: (_) {
        return AlertDialog(
          backgroundColor: const Color(0xFF2A1655),
          title: Text(tr('إبلاغ', "Report"), style: TextStyle(color: Colors.white)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  tr('صف المشكلة أو البلاغ وسيتم تجهيز نص جاهز للمشاركة مع فريق الدعم.', "Describe the issue to prepare a report you can share with support."),
                  style: TextStyle(color: Colors.white70),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                minLines: 3,
                maxLines: 5,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  hintText: tr('اكتب سبب البلاغ...', "Enter the reason for your report..."),
                  hintStyle: const TextStyle(color: Colors.white54),
                  filled: true,
                  fillColor: Colors.white10,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('إلغاء', "Cancel")),
            ),
            TextButton(
              onPressed: () async {
                final reportText =
                    'dandana chat room report\nRoom ID: ${widget.roomId}\nIssue: ${controller.text.trim()}';
                await Clipboard.setData(ClipboardData(text: reportText));
                if (mounted) Navigator.pop(context);
                _showRoomSnack(tr('تم نسخ نص البلاغ', "Report copied"));
              },
              child: Text(tr('نسخ', "Copy")),
            ),
            ElevatedButton(
              onPressed: () {
                final reportText =
                    'dandana chat room report\nRoom ID: ${widget.roomId}\nIssue: ${controller.text.trim()}';
                Navigator.pop(context);
                Share.share(reportText);
              },
              child: Text(tr('مشاركة', "Share")),
            ),
          ],
        );
      },
    ).whenComplete(controller.dispose);
  }

  /// Leave this room because the user is entering a different one.
  ///

  /// Every callback the room hangs on its voice engine. Called once when the
  /// screen is created and again if the engine is swapped before the room is
  /// joined (a settings refresh moved this room to the other engine).
  void _wireVoiceCallbacks() {
    final roomId = widget.roomId;
    // The voice engine has stopped chasing a peer it cannot reach. Said once:
    // the cause is the same for every peer on that network, and one line is
    // information while five are noise.
    _audioService.onPeerUnreachable = (userId) {
      if (!mounted || _unreachableWarned) return;
      _unreachableWarned = true;
      _showRoomSnack(
        tr('تعذّر الاتصال الصوتي مع بعض الموجودين — شبكتك تمنع الاتصال المباشر', "Could not connect audio with some users — your network blocks direct connections"),
        error: true,
      );
    };

    // These callbacks live on the engine SINGLETON, which outlives this screen
    // (the PiP bubble keeps it running). A callback that reaches for `ref`
    // after dispose throws — the "Cannot use ref after the widget was
    // disposed" the phones reported, once per VAD tick, forever.
    _audioService.onVoiceActivityChanged = (isSpeaking) {
      if (!mounted) return;
      final userId = ref.read(authStateProvider).user?.id;
      if (userId == null) return;
      ref.read(roomControllerProvider(widget.roomId).notifier)
          .broadcastMySpeaking(userId, isSpeaking);
    };

    _audioService.onVoiceUsersUpdated = (users) {
      // Engine peers drive voice state only; membersCount comes from the server.
      debugPrint("🔥 UPDATE UI USERS: $users");
      if (!mounted) return;
      ref.read(roomControllerProvider(roomId).notifier).setVoiceUsers(users);
    };
  }

  /// "مع دخولي اي غرفه اخرج تلقائي من الغرفه اللي كنت فيها": everything that
  /// kept the user present here is ended — the voice session (which releases
  /// the microphone and tells the other room's peers we are gone), the seat and
  /// the room membership on the server, the bubble if it is showing this room,
  /// and finally this screen itself, so Back cannot return to a room we left.
  Future<void> _closeForRoomSwitch() async {
    if (_leavingForSwitch) return;
    _leavingForSwitch = true;
    debugPrint('🚪 leaving room ${widget.roomId} for another room');

    try {
      _audioService.disableVAD();
      await _audioService.leaveVoice();
    } catch (e) {
      debugPrint('room switch: audio teardown failed: $e');
    }

    // The seat only comes free when the server is told. Prefer the controller
    // (it also unbinds its listeners); fall back to the raw socket when this
    // screen is already gone, which is the PiP case.
    var toldServer = false;
    if (mounted) {
      try {
        ref.read(roomControllerProvider(widget.roomId).notifier).closeRoom();
        toldServer = true;
      } catch (e) {
        debugPrint('room switch: closeRoom failed: $e');
      }
    }
    if (!toldServer && _myUserId != null) {
      SocketService().leaveRoom(roomId: widget.roomId, userId: _myUserId!);
    }

    // Before the next room registers its own: these are removed by identity now,
    // but cancelling here also stops this screen reacting to events for a room
    // it has just left.
    _releaseRoomSocketBindings();

    if (mounted) {
      try {
        final pip = ref.read(pipProvider);
        if (pip.isActive && pip.roomId == widget.roomId) {
          ref.read(pipProvider.notifier).deactivate();
        }
      } catch (_) {}

      final route = ModalRoute.of(context);
      if (route != null && route.isActive) {
        Navigator.of(context).removeRoute(route);
      }
    }
  }

  @override
  void initState() {
    debugPrint('🟣 RoomScreen.initState room=${widget.roomId}');
    CrashReporter.breadcrumb('room ${widget.roomId} enter');
    CrashReporter.setRoom(widget.roomId);
    super.initState();
    _soundSettings = RoomSoundSettings(widget.roomId)..addListener(_updateEntryVolume);
    AudioRoute.instance.roomMuted.addListener(_updateEntryVolume);
    _recordingSub = ScreenRecordService.instance.events.listen((state) {
      if (mounted) setState(() => _isScreenRecording = state['recording'] == true);
    });
    AudioController.instance.initialize();
    AudioRoute.instance.register(_audioPlayer);
    // SPEC52 #3 — automatic routing needs BLUETOOTH_CONNECT on Android 12+;
    // asked once, never blocks the room.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(AudioRoute.instance.ensureBluetoothPermission());
      unawaited(AudioRoute.instance.applyAutomatic());
      _roomMuted = AudioRoute.instance.roomMuted.value;
      unawaited(_loadImageGiftPolicy());
      CpActivatedPopup.wireOnce(); // SPEC52 #10
      // SPEC52 #48 — what the heartbeat reports as my voice state.
      SocketService().micMutedProvider = () => _audioService.isMicMuted;
      SocketService().voiceStateProvider = () => _currentSeatNumber == null
          ? 'listening'
          : (_currentSeatMuted ? 'muted' : 'publishing');
    });

    // The engine is per ROOM (the server can put one room on the SFU while
    // the rest stay on the mesh), chosen once here from the settings cache.
    // The cache is refreshed again below, before the room is joined.
    _audioService = VoiceEngine.forRoom(widget.roomId);

    _loadActiveItems(); // 🔥 ADD THIS

    // A2 — the saved تقليل الضوضاء choice, loaded before the first capture so
    // the mic opens with the constraint the user actually chose.
    unawaited(_audioService.restorePreferences().then((_) {
      if (!mounted) return;
      setState(() => _noiseReduction = _audioService.noiseSuppression);
    }));

    // A3 — the saved speaker choice and volume, applied before anything can
    // make a sound.
    unawaited(AudioRoute.instance.restore().then((_) {
      if (!mounted) return;
      setState(() => _volumeLevel = AudioRoute.instance.masterVolume);
      unawaited(AudioRoute.instance.apply());
      unawaited(AudioRoute.instance.applyVolume());
      // AudioRoute.apply() reaches the game/effect players only. The room's own
      // VOICE is routed by the WebRTC side, which had already been initialised
      // with the default (loudspeaker) by the time the saved choice finished
      // loading — so a user who had chosen the earpiece got the room out of the
      // speaker and everything else out of the earpiece. Re-assert it here.
      unawaited(_audioService.reapplyAudioRoute());
    }));

    // A1 — the foreground service starts on ENTERING the room, not on taking a
    // mic. Everyone in the room needs the process kept alive: a listener who
    // backgrounded the app had no service at all, so Android was free to
    // freeze the process, the socket went with it, and the client's
    // "كأنه لم يخرج من الروم إطلاقاً" held only for speakers. Taking a seat
    // still calls start() again, which only refreshes the notification text.
    unawaited(RoomAudioKeepAlive.instance.start());

    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 5), () {    });
    // Listen for keyboard visibility changes


    WidgetsBinding.instance.addObserver(this);

    // من المتحدث: the audio service reports my own mic transitions; the
    // controller paints my ring and tells the rest of the room.
    //
    // This used to re-`initialize()` the whole audio service on every
    // transition — a full WebRTC setup several times a second once the
    // detector actually started firing.
    _wireVoiceCallbacks();

    _topChatFocus.addListener(() {
      if (!_topChatFocus.hasFocus && _showChatPanel) {

      }
    });

    // Bind the new gift socket; GiftAnimationOverlay handles its own subscriptions.
    _giftSocket.bind();

    // A20 — credit the recipient's under-mic total the instant the gift lands,
    // instead of waiting for the 25-second poll. Same event the animation is
    // already driven by, so the number and the animation move together.
    _giftEarningsSub = _giftSocket.sentStream.listen((event) {
      if (!mounted) return;
      if (event.roomId != null && event.roomId != widget.roomId) return;
      ref.read(roomControllerProvider(widget.roomId).notifier).applyGiftEarning(
            recipientId: event.recipientId,
            // A lucky gift counts only its host share for the recipient.
            coins: event.recipientCoins,
          );
    });

    // Pull video gift clips into the cache now, so the first person to receive
    // one doesn't stall on a download while everyone else has already heard it.
    unawaited(_giftRepository.warmVideoCache());

    Future.microtask(() {
      ref.read(roomControllerProvider(widget.roomId).notifier)
          .loadRoomDetails(); // 🔥 ADD THIS
    });

    _live = ref.read(roomLiveProvider(widget.roomId).notifier);
    _live.bind();
    // ✅ Initialize audio service first (safe)

    if (!mounted) return; // ✅ stop if disposed

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // One room at a time. Whatever room still owns the voice session — a
      // screen further down the stack, or the PiP bubble — is left first, and
      // we wait for it: both rooms share one WebRTC service, and starting this
      // one while the other is still tearing down is how the microphone ended
      // up published into the room the user thought they had left.
      _myUserId = ref.read(authStateProvider).user?.id;
      await ActiveRoom.instance.enter(widget.roomId, _closeForRoomSwitch);
      if (!mounted) return;

      // Fresh word from the server on which engine THIS room is on. The two
      // engines cannot hear each other, so entering on a stale cached choice
      // would put this phone alone in a silent room. Bounded wait; on failure
      // the cached choice stands.
      await VoiceEngineConfig.refresh();
      if (!mounted) return;
      final fresh = VoiceEngine.forRoom(widget.roomId);
      if (!identical(fresh, _audioService)) {
        debugPrint('🎚️ engine changed before join — rewiring');
        _audioService = fresh;
        _wireVoiceCallbacks();
        unawaited(_audioService.restorePreferences());
      }

      // Re-assert it AFTER the old room's teardown: leaving a room stops the
      // mic foreground service, and initState started it for this one before
      // that teardown ran. Starting it again only refreshes the notification.
      unawaited(RoomAudioKeepAlive.instance.start(
        roomName: ref.read(roomsProvider).findById(widget.roomId)?.name,
      ));

      final controller = ref.read(roomControllerProvider(widget.roomId).notifier);

      // Locked-room gate: register the denial listener BEFORE joining, otherwise
      // the server's join_denied (a broadcast event) fires while nobody is
      // listening and is dropped — the PIN dialog would never appear.
      _joinDeniedSub = SocketService().joinDeniedStream.listen((data) {
        if (!mounted) return;
        final rid = data['roomId'];
        if (rid != null && rid != widget.roomId) return;
        final reason = data['reason'];
        CrashReporter.event('room', 'join denied: $reason', level: 'warn');
        if (reason == 'banned') {
          _showRoomSnack(
            (data['message'] ?? tr('تم طردك من هذه الغرفة', "You were kicked from this room")).toString(),
            error: true,
          );
          Navigator.of(context).maybePop();
          return;
        }
        if (reason == 'closed') {
          _showRoomSnack(tr('الغرفة مغلقة', "Room closed"), error: true);
          Navigator.of(context).maybePop();
          return;
        }
        _promptRoomAccessCode(
          canHiddenBypass: data['canHiddenBypass'] == true,
          wrongCode: data['wrongCode'] == true,
        );
      });

      // Live room background change (admin set a new background).
      _onRoomSocketEvent('room_background_changed', (data) {
        if (!mounted || data is! Map) return;
        final rid = data['roomId'];
        if (rid != null && rid != widget.roomId) return;
        final url = data['backgroundImageUrl']?.toString();
        ref
            .read(roomControllerProvider(widget.roomId).notifier)
            .setRoomBackgroundUrlLocal(url ?? '');
      });

      // Admin kicked us live → leave the room immediately.
      _onRoomSocketEvent('kicked_from_room', (data) {
        if (!mounted) return;
        final rid = (data is Map) ? data['roomId'] : null;
        if (rid != null && rid != widget.roomId) return;
        final msg = (data is Map ? data['message'] : null)?.toString() ??
            tr('تم طردك من الغرفة', "You were kicked from the room");
        CrashReporter.event('room', 'kicked: $msg', level: 'warn');
        _showRoomSnack(msg, error: true);
        Navigator.of(context).maybePop();
      });

      _onRoomSocketEvent('room_closed', (data) {
        if (!mounted) return;
        final rid = (data is Map) ? data['roomId'] : null;
        if (rid != null && rid != widget.roomId) return;
        CrashReporter.event('room', 'room closed by owner', level: 'warn');
        _showRoomSnack(tr('تم إغلاق الغرفة من قِبَل المالك', "Room closed by its owner"), error: true);
        Navigator.of(context).maybePop();
      });

      // Dashboard force-closed the room → everyone inside leaves immediately.
      _onRoomSocketEvent('room_force_closed', (data) {
        if (!mounted) return;
        final rid = (data is Map) ? data['roomId'] : null;
        if (rid != null && rid != widget.roomId) return;
        final msg = (data is Map ? data['reason'] : null)?.toString() ??
            tr('تم إغلاق الغرفة من الإدارة', "Room closed by management");
        _showRoomSnack(msg, error: true);
        Navigator.of(context).maybePop();
      });

      // Dashboard renamed the room → refresh so the watched name updates live.
      _onRoomSocketEvent('room_updated', (data) {
        if (!mounted || data is! Map) return;
        final rid = data['roomId'];
        if (rid != null && rid != widget.roomId) return;
        ref.read(roomsProvider.notifier).loadRooms();
      });

      // ✅ LOAD INVENTORY FIRST
      await _loadActiveItems();
      // Each await below is a chance for the user to have left (or been
      // switched out of) this room. `ref` on a disposed screen throws, and the
      // client log showed exactly that, 61 times in a day.
      if (!mounted) return;
      debugPrint("🎬 video url = $_activeSeatEffectUrl");
      // ✅ set from REST list if available (prevents 1-seat fallback)
      final maxSeats = widget.maxSeats;
      if (maxSeats != null && maxSeats > 0) {
        controller.setSeatCountLocal(maxSeats);
      }

      // Mic invitation aimed at ME → قبول / رفض prompt.
      _seatInviteSub = SocketService().seatInviteStream.listen(_onSeatInvite);

      // Outcome of an invitation I sent, so the inviter learns the answer.
      _seatInviteResultSub = SocketService().seatInviteResultStream.listen((data) {
        if (!mounted) return;
        final accepted = data['accepted'] == true;
        final seat = data['seatNumber'];
        final name = (data['username'] ?? '').toString();
        _showRoomSnack(accepted
            ? tr('${name.isEmpty ? 'المستخدم' : name} قبل الصعود إلى المايك $seat', "${name.isEmpty ? 'User' : name} accepted the invitation to mic $seat")
            : tr('${name.isEmpty ? 'المستخدم' : name} رفض دعوة المايك $seat', "${name.isEmpty ? 'User' : name} declined the invitation to mic $seat"));
      });

      // Short of memory: entrance clips still waiting are skipped (10/10).
      MemoryGuard.pressure
        ..removeListener(_dropQueuedEffects)
        ..addListener(_dropQueuedEffects);

      // Subscribe BEFORE joining: the server broadcasts our own entrance effect
      // as part of join_room, and a listener attached afterwards would miss it.
      _seatEffectSub = SocketService().seatEffectStream.listen((event) {
        final videoUrl = event['video'];
        if (videoUrl == null || videoUrl.toString().isEmpty) return;
        // A full-screen clip is a hardware decoder at the clip's resolution,
        // arriving exactly while the room is loading. On a 2–4 GB phone only
        // the user's OWN entrance plays; the others still get the banner.
        // Under 3 GB not even that one (10/10).
        if (DeviceTier.ultraLite ||
            (DeviceTier.lite &&
                event['userId']?.toString() != _myUserId?.toString())) {
          CrashReporter.breadcrumb('fx entry skipped: ${DeviceTier.summary}');
          return;
        }
        _seatEffectQueue.add(videoUrl);
        _tryPlayNextEffect();
      });

      // ✅ open room ONCE
      await controller.openRoom();
      if (!mounted) return;

      final user = ref.read(authStateProvider).user;

      if (user != null) {
        controller.addOnlineUser(
          User(
            id: user.id,
            name: user.name ?? "Me",
          ),
        );
      }

      // NOTE: the entrance effect is no longer played locally here. The server
      // broadcasts `seat_effect` to the whole room on join, so every client —
      // including this one — starts it from the same event at the same moment.


      if (!_roomReady.isCompleted) _roomReady.complete();

      // optional: init audio service early (only if you want)
      final userId = ref.read(authStateProvider).user?.id;
      if (userId != null && !_audioReady) {
        // A2 — join the room LISTEN-ONLY. Every member used to open a live
        // capture on join, so a 30-person room had 30 hot microphones feeding a
        // full mesh. The mic is captured only when a seat is taken, via
        // _audioService.goLive() below.
        await _audioService.initialize(
          roomId: widget.roomId,
          userId: userId,
          listenOnly: true,
        );
        _audioReady = true;
        if (!mounted) return;
        // Start measuring my own mic so the room can see who is talking.
        // Nothing switched this on before, which is why the speaking ring
        // never appeared for anyone.
        _audioService.enableVAD();
        // Step 5: report the perfect-mic self-test result to the room.
        SocketService().reportMicStatus(
          roomId: widget.roomId,
          ok: _audioService.micHealthy,
        );
      }

      _socketErrSub = SocketService().errorStream.listen((msg) {
        if (!mounted) return;

        final normalized = msg.trim().toLowerCase();
        final isReconnectState = normalized.contains('connect') ||
            normalized.contains('reconnect') ||
            normalized.contains('transport close') ||
            normalized.contains('ping timeout');

        final text = isReconnectState
            ? 'Connecting…'
            : (msg.isNotEmpty ? msg : 'Socket error');

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(text)),
        );
      });
    });

    _roomMsgRejectedSub?.cancel();
    _roomMsgRejectedSub = SocketService().roomMessageRejectedStream.listen((r) {
      if (!mounted) return;
      final msg = r['message']?.toString() ?? tr('تعذّر إرسال الرسالة', "Could not send message");
      _showRoomSnack(msg, error: true);
    });

    _userEventSub?.cancel();
    _userEventSub = SocketService().userEventStream.listen((event) {
      if (!mounted) return;
      // Some backends omit roomId on user join/leave. Treat 0 as "current room".
      if (event.roomId != 0 && event.roomId != widget.roomId) return;
      final notifier = ref.read(roomControllerProvider(widget.roomId).notifier);

      if (event.type == UserEventType.joined) {
        // Only the roster: the chat line comes from `user_entered` (with the
        // VIP/level tags), so announcing here too printed every entrance twice.
        notifier.addOnlineUser(
          User(
            id: event.userId,
            name: event.username,
          ),
        );
      }

      if (event.type == UserEventType.left) {
        notifier.removeOnlineUser(event.userId);
      }
    });

    // Legacy gift socket listeners removed.
    // GiftSocketService (bound above) feeds GiftAnimationOverlay,
    // which renders gift_sent / gift_legendary_incoming / gift_broadcast.
  }

  late final RoomLiveNotifier _live;

  /// Are we currently suspended (screen locked / app in the background)?
  bool _lifecycleBackgrounded = false;


  @override
  void didChangeAppLifecycleState(AppLifecycleState appState) {
    super.didChangeAppLifecycleState(appState);
    final user = ref.read(authStateProvider).user;
    if (user == null) return;
    // SPEC52 #47 — back in the foreground after a failed reconnect cycle:
    // start a new one straight away.
    if (appState == AppLifecycleState.resumed && SocketService().gaveUp.value) {
      SocketService().retryNow();
    }

    if (appState == AppLifecycleState.paused ||
        appState == AppLifecycleState.detached) {
      // Screen locked / app backgrounded. NOTHING changes: the user stays in
      // the room, on his seat, and — per the client rule "لو انا مشغل اغاني او
      // بتكلم لم يتغير شي اذا كنت خارج الغرفه" — his MIC AND MUSIC KEEP
      // RUNNING. This used to force-mute on background, so stepping out of the
      // app for a second cut you off mid-sentence and stopped the room music.
      // Only an explicit exit leaves the room or closes the mic.
      //
      // If the OS kills the websocket anyway, the server keeps the seat until
      // the user actually leaves (ROOM_DISCONNECT_GRACE_MS).
      if (_lifecycleBackgrounded) return;
      _lifecycleBackgrounded = true;
    } else if (appState == AppLifecycleState.resumed && _lifecycleBackgrounded) {
      _lifecycleBackgrounded = false;
      // Back in the foreground → re-sync state (and restore the mic if it was
      // live). No re-entrance: we never left.
      unawaited(_resumeInRoom());
    }
  }

  static const String _kBgHintAt = 'bg_activity_hint_at';
  static const String _kBgHintCount = 'bg_activity_hint_count';

  /// OPPO, realme and Xiaomi cut an app's network as soon as it leaves the
  /// screen, foreground service or not (29/09: voice and socket dead within a
  /// second of "lifecycle paused", every time, for the same users). Only the
  /// user can lift that, in the phone's settings. So when it has just happened
  /// to them, and at most once every 3 days and 3 times in all, say so.
  Future<void> _maybeAskForBackgroundActivity() async {
    if (kIsWeb || !Platform.isAndroid) return;
    if (!LiveKitVoiceEngine().takeBackgroundDrop()) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final count = prefs.getInt(_kBgHintCount) ?? 0;
      final last = prefs.getInt(_kBgHintAt) ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (count >= 3 || now - last < const Duration(days: 3).inMilliseconds) return;
      if (!mounted) return;
      await prefs.setInt(_kBgHintAt, now);
      await prefs.setInt(_kBgHintCount, count + 1);
      CrashReporter.breadcrumb('bg activity hint shown #${count + 1}');
      if (!mounted) return;
      final open = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('الصوت اتقطع وانت برّه التطبيق', "Audio stopped while the app was in the background")),
          content: Text(
            tr('الموبايل بيوقف النت عن التطبيق لما تخرج منه، علشان يوفّر البطارية.\n\n'
            'علشان الصوت يفضل شغال:\n'
            'افتح الإعدادات ← البطارية ← واختار «السماح بالنشاط في الخلفية» '
            'أو «بدون قيود».', "Your phone stops the app from using the internet in the background to save battery.\n\nTo keep audio playing:\nOpen Settings ← Battery ← and choose “Allow background activity” or “Unrestricted”."),
            textDirection: TextDirection.rtl,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(tr('لاحقاً', "Later")),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(tr('فتح الإعدادات', "Open settings")),
            ),
          ],
        ),
      );
      if (open == true) {
        // The system's one-tap "always run in the background?" dialog first;
        // the app's settings page (OEM battery toggles) only if it is refused
        // or was already granted and the phone cut us anyway.
        final exempt = Permission.ignoreBatteryOptimizations;
        if (!await exempt.isGranted && (await exempt.request()).isGranted) {
          CrashReporter.breadcrumb('bg activity hint -> exemption granted');
          return;
        }
        CrashReporter.breadcrumb('bg activity hint -> settings');
        await openAppSettings();
      }
    } catch (e) {
      debugPrint('background activity hint failed: $e');
    }
  }

  /// Re-establish the live session after the app comes back to the foreground.
  Future<void> _resumeInRoom() async {
    try {
      await ref
          .read(roomControllerProvider(widget.roomId).notifier)
          .resyncAfterForeground();
    } catch (e) {
      debugPrint('resume resync failed: $e');
    }
    if (!mounted) return;

    // Put the output route back before anything else. An interruption — a call
    // above all — leaves the phone in the audio mode IT wanted, and that outlives
    // the interruption: the room comes back on the wrong output, or inaudible.
    // This is for everyone in the room; a listener has no microphone to repair
    // but still has to hear it.
    if (_audioReady) {
      try {
        await _audioService.reapplyAudioRoute();
      } catch (e) {
        debugPrint('resume route restore failed: $e');
      }
    }
    unawaited(AudioRoute.instance.apply());
    unawaited(AudioRoute.instance.applyVolume());
    unawaited(_maybeAskForBackgroundActivity());

    // The mic was NOT closed on the way out — this only repairs it if the OS
    // (a phone call, another app grabbing the microphone) interrupted it while
    // we were away. Re-enabling an already-live mic is a no-op.
    //
    // This used to be gated on a flag remembered at background time, which meant
    // a mic interrupted while ALREADY muted-by-the-OS was never repaired. The
    // seat is the authority on whether this user should be transmitting, and it
    // is checked right below — including their own mute, which goes through the
    // server like any other.
    //
    // Only reopen the mic if the seat is still ours and still allowed to talk —
    // an admin may have muted us (or taken the seat) while we were away.
    final me = ref.read(authStateProvider).user?.id;
    final state = ref.read(roomControllerProvider(widget.roomId));
    SeatData? seat;
    for (final s in state.seats.values) {
      if (s.userId == me) { seat = s; break; }
    }
    if (seat == null ||
        _audioService.isMicMuted ||
        seat.isMuted ||
        seat.forceMuted ||
        state.mutedSeats.contains(seat.seatNumber)) {
      return;
    }

    try {
      await AudioController.instance.setMicEnabled(true);
      if (_audioReady) {
        // A phone call is the common interruption, and it does not end politely:
        // the capture is taken away and the track never comes back on its own.
        // "مع اغلاق المكالمه المفروض الوضع يرجع كما كان" — so check the microphone
        // and re-acquire it if it died, instead of enabling a dead track and
        // reporting success. No-op when it is healthy.
        await _audioService.ensureMicAlive();
        await _audioService.unmuteAudio();
      }
    } catch (e) {
      debugPrint('resume mic restore failed: $e');
    }
  }

  @override
  void dispose() {
    AudioRoute.instance.roomMuted.removeListener(_updateEntryVolume);
    _soundSettings.removeListener(_updateEntryVolume);
    _soundSettings.dispose();
    _effectsLayout.dispose();
    _topBarsHeight.dispose();
    _foregroundBarsHeight.dispose();
    _cpMicTimer?.cancel();
    _comboTimer?.cancel();
    _recordingSub?.cancel();
    unawaited(ScreenRecordService.instance.stop());
    // Close the room and dispose resources
    debugPrint('🟣 RoomScreen.dispose room=${widget.roomId} pip=$_handedOffToPip');
    CrashReporter.breadcrumb(
      'room ${widget.roomId} leave (pip=$_handedOffToPip switch=$_leavingForSwitch)',
    );
    if (!_handedOffToPip) CrashReporter.setRoom(null);

    // Same leak as the room controller's: these were registered in initState on
    // the SocketService SINGLETON and never removed, so every room opened left
    // another copy behind for the life of the process. Open ten rooms and one
    // `room_closed` fired ten times — ten snackbars and ten Navigator pops.
    // Removed by handler identity, so this can never take another screen's
    // listeners with it; already done when we are leaving for another room.
    _releaseRoomSocketBindings();

    // A23 — everything that carries the room's VOICE is skipped when the screen
    // is being handed to the PiP bubble. The visual resources below are torn
    // down either way; they have nothing to do with the audio.
    if (_leavingForSwitch) {
      // Already torn down by _closeForRoomSwitch, and the room being entered
      // now owns the audio session — including the foreground service, which
      // must keep running across the switch.
      debugPrint('🟣 audio handed to the next room room=${widget.roomId}');
    } else if (!_handedOffToPip) {
      ActiveRoom.instance.release(widget.roomId);
      AudioController.instance.deactivate();
      _audioService.dispose();
      // The ongoing mic notification belongs to the session that just ended.
      unawaited(RoomAudioKeepAlive.instance.stop());
    } else {
      // The bubble has no gift overlay and no seat cards, so nothing is left to
      // paint a ring on — but the detector keeps running so the ring is correct
      // the moment the room is re-opened.
      debugPrint('🟣 audio kept alive for PiP room=${widget.roomId}');
    }

    AudioRoute.instance.unregister(_audioPlayer);
    // Unawaited dispose can fail after the screen is gone; never let that
    // surface as an uncaught error.
    _audioPlayer.dispose().catchError((Object _) {});
    _roomImageCtrl.dispose();
    _bgImageCtrl.dispose();
    _seatVideoController?.dispose();
    _externalTextController.dispose(); // Dispose the external controller
    _chatController.dispose();
    _chatFocus.dispose();
    _topChatFocus.dispose();
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);

    super.dispose();
  }

  bool _sendingRoomImage = false;

  // SPEC52 #17 — image-gift policy from the server (never decided locally).
  bool _imageGiftAllowed = true;
  String _imageGiftMode = 'lock';
  int _imageGiftMinVip = 0;

  Future<void> _loadImageGiftPolicy() async {
    try {
      final res = await DioClient.dio.get('/messages/room-image-policy');
      final d = (res.data is Map ? res.data['data'] : null) as Map?;
      if (d == null || !mounted) return;
      setState(() {
        _imageGiftAllowed = d['allowed'] != false;
        _imageGiftMode = d['mode']?.toString() == 'hide' ? 'hide' : 'lock';
        _imageGiftMinVip = (d['minVip'] as num?)?.toInt() ?? 0;
      });
    } catch (_) {/* keep the button usable; the server still checks the send */}
  }
  StreamSubscription<Map<String, dynamic>>? _roomMsgRejectedSub;

  /// صور في شات الروم — same picker settings as the DM picture, same upload
  /// endpoint, then one socket emit. Whether this user may is the server's
  /// call (room_image_min_vip in لوحة التحكم).
  Future<void> _pickAndSendRoomImage() async {
    try {
      final picked = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 82,
        maxWidth: 1600,
      );
      if (picked == null || !mounted) return;
      setState(() => _sendingRoomImage = true);
      final url = await MessageRepository().uploadChatImage(picked.path);
      if (url.isEmpty) throw Exception('upload failed');
      if (!mounted) return;
      ref.read(roomControllerProvider(widget.roomId).notifier).sendRoomImage(imageUrl: url);
      _closeChat();
      _topChatFocus.unfocus();
      setState(() => _showChatPanel = false);
    } catch (e) {
      if (!mounted) return;
      final msg = e is DioException && e.response?.data is Map
          ? (e.response!.data['message']?.toString() ?? tr('تعذّر إرسال الصورة', "Could not send image"))
          : tr('تعذّر إرسال الصورة', "Could not send image");
      _showRoomSnack(msg, error: true);
    } finally {
      if (mounted) setState(() => _sendingRoomImage = false);
    }
  }

  void _sendText() {
    final state = ref.read(roomControllerProvider(widget.roomId));
    final hint = _chatDisabledHint(state, ref.read(authStateProvider).user?.id);
    if (hint != null) {
      _showRoomSnack(hint, error: true);
      return;
    }
    final text = _externalTextController.text.trim();
    if (text.isEmpty) return;
    ref.read(roomControllerProvider(widget.roomId).notifier).sendRoomMessage(message: text);
    _externalTextController.clear();
  }
  /// A20 — live seat-earnings updates driven by the gift socket.
  StreamSubscription<GiftSendEvent>? _giftEarningsSub;

  bool _audioReady = false;

  final ImagePicker _picker = ImagePicker();

  Future<void> _pickAndUploadRoomImage(_RoomImageType type) async {
    // Untouched pick: an animated (VIP) picture keeps its animation.
    final picture = await pickRoomPicture();
    if (picture == null) return;

    final url = await _uploadBytesToServer(picture.bytes, picture.filename);
    if (url == null) return;

    // If you still want to apply locally:
    if (type == _RoomImageType.roomImage) {
      ref.read(roomControllerProvider(widget.roomId).notifier).setRoomImageUrlLocal(url);
    } else {
      ref.read(roomControllerProvider(widget.roomId).notifier).setRoomBackgroundUrlLocal(url);
    }
  }

  Future<String?> _uploadImageToServer(File file) async {
    try {
      final bytes = await file.readAsBytes();
      final filename = file.path.split('/').last;
      return await _uploadBytesToServer(bytes, filename);
    } catch (e) {
      debugPrint("❌ UPLOAD ERROR: $e");
      return null;
    }
  }

  Future<String?> _uploadImageToServerFromXFile(XFile xfile) async {
    try {
      final bytes = await xfile.readAsBytes();
      final filename = xfile.name.isNotEmpty ? xfile.name : 'image.jpg';
      return await _uploadBytesToServer(bytes, filename);
    } catch (e) {
      debugPrint("❌ UPLOAD ERROR: $e");
      return null;
    }
  }

  Future<String?> _uploadBytesToServer(Uint8List bytes, String filename) async {
    try {
      final form = FormData.fromMap({
        'image': MultipartFile.fromBytes(bytes, filename: filename),
      });
      final res = await DioClient.dio.post('/upload/image', data: form);
      final url = res.data?['imageUrl']?.toString();
      debugPrint("✅ Uploaded URL: $url");
      return url;
    } catch (e) {
      debugPrint("❌ UPLOAD ERROR: $e");
      return null;
    }
  }

  Future<void> _updateRoomImageInBackend(String imageUrl, {required bool isCover}) async {
    try {
      final dio = DioClient.dio;

      final body = isCover
          ? {"coverImageUrl": imageUrl}
          : {"backgroundImageUrl": imageUrl};

      await dio.patch(
        "/rooms/${widget.roomId}",   // ✅ REMOVE /api/v1
        data: body,
      );


      debugPrint("✅ Room image saved in database");
    } catch (e) {
      debugPrint("❌ Update room image failed: $e");
    }
  }

  /// #6: admin taps the room name/photo → dialog to edit the room name & cover.
  Future<void> _showEditRoomDialog() async {
    final current = ref.read(roomsProvider).findById(widget.roomId)?.name ?? '';
    final ctrl = TextEditingController(text: current);
    await showDialog(
      context: context,
      builder: (dctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF1E1347),
          title: Text(tr('تعديل الغرفة', "Edit room"), style: TextStyle(color: Colors.white)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  labelText: tr('اسم الغرفة', "Room name"),
                  labelStyle: TextStyle(color: Colors.white70),
                  enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
                ),
              ),
              const SizedBox(height: 14),
              TextButton.icon(
                onPressed: () async {
                  Navigator.pop(dctx);
                  await _pickAndUploadRoomCover();
                },
                icon: const Icon(Icons.photo_camera, color: Color(0xFF4ECDC4)),
                label: Text(tr('تغيير صورة الغرفة', "Change room image"), style: TextStyle(color: Color(0xFF4ECDC4))),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dctx), child: Text(tr('إلغاء', "Cancel"), style: TextStyle(color: Colors.white54))),
            TextButton(
              onPressed: () async {
                final newName = ctrl.text.trim();
                Navigator.pop(dctx);
                if (newName.isNotEmpty && newName != current) {
                  try {
                    await DioClient.dio.patch('/rooms/${widget.roomId}', data: {'name': newName});
                    await ref.read(roomControllerProvider(widget.roomId).notifier).loadRoomDetails();
                    if (mounted) setState(() {});
                  } catch (e) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('تعذّر حفظ الاسم: $e', "Could not save name: $e"))));
                    }
                  }
                }
              },
              child: Text(tr('حفظ', "Save"), style: TextStyle(color: Color(0xFFFFD700))),
            ),
          ],
        ),
      ),
    );
  }

  /// Pick an image and set it as the room cover (used by the edit dialog).
  Future<void> _pickAndUploadRoomCover() async {
    try {
      final picture = await pickRoomPicture();
      if (picture == null) return;
      final uploaded = await _uploadBytesToServer(picture.bytes, picture.filename);
      if (uploaded != null && uploaded.isNotEmpty) {
        await _updateRoomImageInBackend(uploaded, isCover: true);
        await ref.read(roomControllerProvider(widget.roomId).notifier).loadRoomDetails();
        if (mounted) setState(() {});
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('تعذّر رفع الصورة: $e', "Could not upload image: $e"))));
      }
    }
  }


  /// Two ways to set a room background: pick from the store, or upload a file.
  Future<void> _openBackgroundChooser() async {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1A0E3E),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.all(14),
                child: Text(tr('تغيير خلفية الغرفة', "Change room background"),
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold)),
              ),
              ListTile(
                leading: const Icon(Icons.storefront, color: Colors.amberAccent),
                title: Text(tr('خلفياتي والمتجر', "My backgrounds and store"),
                    style: TextStyle(color: Colors.white)),
                onTap: () {
                  Navigator.pop(ctx);
                  _openStoreBackgroundPicker();
                },
              ),
              ListTile(
                leading:
                    const Icon(Icons.upload_file, color: Colors.lightBlueAccent),
                title: Text(tr('رفع من الجهاز', "Upload from device"),
                    style: TextStyle(color: Colors.white)),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickUploadAndSaveRoomImage(isBackground: true);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  /// Grid of store background products; tapping one sets it as the room bg.
  Future<void> _openStoreBackgroundPicker() async {
    // SPEC52 #22 — «خلفياتي» = free + bought + granted to ME only (from the
    // server); the store tab lists what can still be bought.
    List<dynamic> backgrounds = [];
    List<dynamic> storeOnly = [];
    try {
      final res = await DioClient.dio.get('/room-admin/backgrounds/mine');
      final data = res.data?['data'];
      if (data is Map) {
        backgrounds = [
          for (final p in (data['mine'] as List? ?? const []))
            {'name': p['name'], 'preview_url': p['previewUrl'], 'file_url': p['url'], 'source': p['source']}
        ];
        storeOnly = [
          for (final p in (data['store'] as List? ?? const []))
            {'name': p['name'], 'preview_url': p['previewUrl'], 'file_url': p['url'], 'price': p['priceCoins']}
        ];
      }
    } catch (e) {
      _showRoomSnack(tr('تعذر تحميل الخلفيات: $e', "Could not load backgrounds: $e"), error: true);
      return;
    }
    if (!mounted) return;
    if (backgrounds.isEmpty && storeOnly.isEmpty) {
      _showRoomSnack(tr('لا توجد خلفيات بعد', "No backgrounds yet"), error: true);
      return;
    }
    if (storeOnly.isNotEmpty) {
      final pick = await showModalBottomSheet<String>(
        context: context,
        backgroundColor: const Color(0xFF1A0E3E),
        builder: (c) => Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                leading: const Icon(Icons.collections, color: Colors.amberAccent),
                title: Text(tr('خلفياتي (${backgrounds.length})', "My backgrounds (${backgrounds.length})"), style: const TextStyle(color: Colors.white)),
                onTap: () => Navigator.pop(c, 'mine'),
              ),
              ListTile(
                leading: const Icon(Icons.storefront, color: Colors.lightBlueAccent),
                title: Text(tr('المتجر (${storeOnly.length})', "Store (${storeOnly.length})"), style: const TextStyle(color: Colors.white)),
                subtitle: Text(tr('اشترِ الخلفية من المتجر لتظهر في خلفياتي', "Buy a background from the store to add it to My backgrounds"), style: TextStyle(color: Colors.white54, fontSize: 11)),
                onTap: () => Navigator.pop(c, 'store'),
              ),
            ]),
          ),
        ),
      );
      if (!mounted || pick == null) return;
      if (pick == 'store') {
        Navigator.pushNamed(context, '/store');
        return;
      }
    }
    if (backgrounds.isEmpty) {
      _showRoomSnack(tr('لا توجد خلفيات في «خلفياتي» بعد', "No backgrounds in My backgrounds yet"), error: true);
      return;
    }
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1A0E3E),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.6,
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.all(14),
                child: Text(tr('خلفياتي', "My backgrounds"),
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold)),
              ),
              Expanded(
                child: GridView.builder(
                  padding: const EdgeInsets.all(12),
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: 0.7,
                  ),
                  itemCount: backgrounds.length,
                  itemBuilder: (_, i) {
                    final p = backgrounds[i] as Map;
                    final url =
                        (p['preview_url'] ?? p['file_url'])?.toString() ?? '';
                    return GestureDetector(
                      onTap: () {
                        Navigator.pop(ctx);
                        _setRoomBackgroundFromUrl(url);
                      },
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Stack(fit: StackFit.expand, children: [
                          if (url.isNotEmpty)
                            AppNetworkImage(url,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Container(
                                    color: Colors.white10,
                                    child: const Icon(Icons.image,
                                        color: Colors.white30)))
                          else
                            Container(color: Colors.white10),
                          Positioned(
                            bottom: 0,
                            left: 0,
                            right: 0,
                            child: Container(
                              padding: const EdgeInsets.all(6),
                              color: Colors.black54,
                              child: Text((p['name']?.toString() ?? ''),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: Colors.white, fontSize: 12)),
                            ),
                          ),
                        ]),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _setRoomBackgroundFromUrl(String url) async {
    if (url.isEmpty) return;
    try {
      await _api.updateRoomBackground({
        'roomId': widget.roomId,
        'room_id': widget.roomId,
        'backgroundImageUrl': url,
      });
      ref
          .read(roomControllerProvider(widget.roomId).notifier)
          .setRoomBackgroundUrlLocal(url);
      _showRoomSnack(tr('تم تعيين خلفية الغرفة', "Room background set"));
    } catch (e) {
      _showRoomSnack(tr('تعذر تعيين الخلفية: $e', "Could not set background: $e"), error: true);
    }
  }

  Future<void> _pickUploadAndSaveRoomImage({
    required bool isBackground,
  }) async {
    try {
      // A device background is rented, not bought. Price and term come from
      // the server so the dashboard can retune them without an app release —
      // the old hardcoded "20,000" quoted a price that no longer applies.
      if (isBackground) {
        int price = 1000;
        int days = 20;
        try {
          final res = await DioClient.dio.get('/settings');
          final data = res.data is Map ? (res.data['data'] ?? res.data) : null;
          if (data is Map) {
            price = int.tryParse('${data['roomBackgroundPriceCoins'] ?? ''}') ?? price;
            days = int.tryParse('${data['roomBackgroundDays'] ?? ''}') ?? days;
          }
        } catch (_) {
          // Fall back to the documented defaults; the server charges the real
          // price either way, this text is only what we promise up front.
        }
        final priceText = price.toString().replaceAllMapped(
            RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: const Color(0xFF2A1A5E),
            title: Text(tr('خلفية مخصصة', "Custom background"), style: TextStyle(color: Colors.white)),
            content: Text(
                tr('سيتم خصم $priceText كوينز لرفع خلفية من جهازك، وتستمر $days يوماً. متابعة؟', "Uploading a background from your device costs $priceText coins and lasts $days days. Continue?"),
                style: const TextStyle(color: Colors.white70)),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('إلغاء', "Cancel"))),
              ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('متابعة', "Continue"))),
            ],
          ),
        );
        if (ok != true) return;
      }

      final picked = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 85,
      );

      if (picked == null) return;

      // 1️⃣ Upload image (bytes-based, works on web + mobile)
      final uploadedUrl = await _uploadImageToServerFromXFile(picked);
      if (uploadedUrl == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(tr('فشل الرفع', 'Upload failed'))),
          );
        }
        return;
      }

      // 2️⃣ Save in database. Backgrounds go through the room-admin endpoint
      // (persists + broadcasts room_background_changed + works for admins, not
      // just the owner). Cover image still uses the owner PATCH.
      if (isBackground) {
        await _api.updateRoomBackground({
          'roomId': widget.roomId,
          'room_id': widget.roomId,
          'backgroundImageUrl': uploadedUrl,
          'chargeUpload': true,
        });
      } else {
        await _updateRoomImageInBackend(uploadedUrl, isCover: true);
      }

      // 3️⃣ Update local UI
      final notifier =
      ref.read(roomControllerProvider(widget.roomId).notifier);

      if (isBackground) {
        notifier.setRoomBackgroundUrlLocal(uploadedUrl);
      } else {
        notifier.setRoomImageUrlLocal(uploadedUrl);
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isBackground
                  ? 'Background updated successfully'
                  : 'Room image updated successfully',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('خطأ: $e', 'Error: $e'))),
        );
      }
    }
  }

  void _openMessagesSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) {
        return DraggableScrollableSheet(
          initialChildSize: 0.6, // ✅ 60% height
          minChildSize: 0.35,    // collapsed
          maxChildSize: 0.95,    // expanded
          expand: false,
          builder: (context, scrollController) {
            return BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                child: Container(
              decoration: const BoxDecoration(
                color: Color(0xFF0F0F12),
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(22),
                ),
              ),
              child: Column(
                children: [
                  // ===== Drag Handle =====
                  const SizedBox(height: 10),
                  Container(
                    width: 46,
                    height: 5,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),

                  const SizedBox(height: 10),

                  // ===== Header =====
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Icon(Icons.message, color: Colors.white),
                        SizedBox(width: 8),
                        Text(
                          tr("الرسائل", "Messages"),
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 11),

                  // ===== CONTENT =====
                  Expanded(
                    child: ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(22),
                      ),
                      child: StatefulBuilder(
                        builder: (context, setModalState) {
                          // 👇 if chat is opened
                          if (_activeConversationId != null) {
                            return ChatScreen(
                              partnerId: _activeUserId!,
                              partnerName: _activeUserName!,
                              partnerAvatarUrl: _activeAvatar,
                              onBack: () {
                                setModalState(() {
                                  _activeConversationId = null;
                                });
                              },
                            );
                          }

                          // 👇 otherwise show conversations list
                          return MessagesScreen(
                            onOpenChat: (c) {
                              setModalState(() {
                                _activeConversationId = c.conversationId;
                                _activeUserId = c.partnerId;
                                _activeUserName = c.partnerName;
                                _activeAvatar = c.partnerAvatar;
                              });
                            },
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
                )
            );
          },
        );
      },
    );
  }

  void _openUsersList(BuildContext context, state) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF141418),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) {
        final users = state.onlineUsers.values.toList();

        return ListView.builder(
          itemCount: users.length,
          itemBuilder: (_, index) {
            final user = users[index];

            SeatData? seat;
            for (final s in state.seats.values) {
              if (s.userId == user.id) {
                seat = s;
                break;
              }
            }

            final isOnSeat = seat != null;

            return ListTile(
              // Everyone here is already in this room, so no مسار badge —
              // just the shared "tap the picture for the profile" gesture.
              leading: TappableAvatar(
                userId: user.id,
                showTrail: false,
                child: CircleAvatar(
                  backgroundImage: user.avatarUrl != null
                      ? appImage(user.avatarUrl!, 40)
                      : null,
                  child: user.avatarUrl == null
                      ? const Icon(Icons.person)
                      : null,
                ),
              ),
              title: Text(user.name, style: const TextStyle(color: Colors.white)),
              subtitle: Text(
                isOnSeat
                    ? 'On seat #${seat.seatNumber}'
                    : 'Listener',
                style: TextStyle(
                  color: isOnSeat ? Colors.greenAccent : Colors.white54,
                ),
              ),
              trailing: Icon(
                isOnSeat ? Icons.mic : Icons.headphones,
                color: isOnSeat ? Colors.green : Colors.grey,
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _saveRoomImagesFromBottomBar({
    required _RoomImageType type,
    required String url,
  }) async {
    await _roomReady.future;

    final notifier = ref.read(roomControllerProvider(widget.roomId).notifier);

    try {
      if (type == _RoomImageType.roomImage) {
        (notifier as dynamic).setRoomImageUrlLocal(url);
      } else {
        (notifier as dynamic).setRoomBackgroundUrlLocal(url);
      }
    } catch (e) {
      debugPrint('⚠️ Missing notifier methods for room images: $e');
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(type == _RoomImageType.roomImage
              ? 'Room image updated'
              : 'Background updated'),
        ),
      );
    }
  }

  /// SPEC52 #11 — games in a ⅔-height sheet with ← / ✕; the room stays.
  void _openGamesSheet(BuildContext context) {
    final seats = _roomSeatsKey.currentContext?.findRenderObject();
    final mq = MediaQuery.of(context);
    final seatsBottom = seats is RenderBox && seats.hasSize
        ? seats.localToGlobal(Offset(0, seats.size.height)).dy
        : mq.padding.top + 150;
    RoomGamesHost.show(context, availableHeight:
        (mq.size.height - mq.padding.bottom - 76 - seatsBottom).clamp(0.0, mq.size.height));
  }

  String? _chatDisabledHint(RoomControllerState state, int? userId) {
    if (state.chatBlockedUserIds.contains(userId)) {
      return tr('تم منعك من الكتابة', 'You are blocked from chatting');
    }
    if (state.chatLocked && userId != state.ownerId && !state.adminIds.contains(userId)) {
      return tr('الكتابة مقفولة', 'Chat is locked');
    }
    return null;
  }

  void _openMicRequests() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF2A1655),
      isScrollControlled: true,
      builder: (_) => Consumer(builder: (context, ref, _) {
        final state = ref.watch(roomControllerProvider(widget.roomId));
        final me = ref.watch(authStateProvider).user?.id;
        final ctrl = ref.read(roomControllerProvider(widget.roomId).notifier);
        return SafeArea(child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .65),
          child: SingleChildScrollView(child: MicQueuePanel(
            queueUserIds: state.micQueue,
            entries: state.micQueueEntries,
            isAdmin: me == state.ownerId || state.adminIds.contains(me),
            myUserId: me,
            onRequest: ctrl.requestMic,
            onCancel: ctrl.cancelMic,
            onApprove: (id) => ctrl.approveMic(userId: id),
            onReject: (id) => ctrl.rejectMic(userId: id),
          )),
        ));
      }),
    );
  }

  Future<void> _confirmMicRequest(int myUserId) async {
    final state = ref.read(roomControllerProvider(widget.roomId));
    final queued = state.micQueue.contains(myUserId);
    final accepted = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(queued ? tr('إلغاء طلب المايك', 'Cancel mic request') : tr('طلب المايك؟', 'Request mic?')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('لا', 'No'))),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('نعم', 'Yes'))),
      ],
    ));
    if (accepted != true || !mounted) return;
    final ctrl = ref.read(roomControllerProvider(widget.roomId).notifier);
    if (queued) { ctrl.cancelMic(); } else { ctrl.requestMic(); }
  }

  void _openMoreMenu(BuildContext context) {
    final auth = ref.read(authStateProvider);
    final state = ref.read(roomControllerProvider(widget.roomId));

    final userId = auth.user?.id;

    final room = ref.read(roomsProvider).findById(widget.roomId);
    final restOwnerId = room?.ownerId ?? room?.owner?.id ?? 0;

    final isAdmin = userId != null &&
        (userId == state.ownerId ||
            state.adminIds.contains(userId) ||
            userId == restOwnerId);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) {
        return SafeArea(
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
            decoration: const BoxDecoration(
              color: Color(0xFF2A1655),
              borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
            ),
            child: SingleChildScrollView(
              child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Consumer(builder: (ctx, ref, _) {
                  final live = ref.watch(roomControllerProvider(widget.roomId));
                  final me = ref.watch(authStateProvider).user?.id;
                  if (me != live.ownerId && !live.adminIds.contains(me)) return const SizedBox.shrink();
                  return Column(children: [
                    SwitchListTile(
                      secondary: const Icon(Icons.comments_disabled, color: Colors.white),
                      title: Text(tr('حظر تيكست الجميع', 'Lock chat for everyone'), style: const TextStyle(color: Colors.white)),
                      value: live.chatLocked,
                      onChanged: (value) => SocketService().emit('room_set_chat_lock', {'roomId': widget.roomId, 'locked': value}),
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.mic, color: Colors.white),
                      title: Text(tr('طلبات المايك', 'Mic requests'), style: const TextStyle(color: Colors.white)),
                      value: live.micRequestRequired,
                      onChanged: (value) => SocketService().emit('room_set_mic_request_mode', {'roomId': widget.roomId, 'required': value}),
                    ),
                  ]);
                }),

                // 🔘 handle
                Container(
                  width: 50,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),

                const SizedBox(height: 20),

                // =======================
                // ⭐ POPULAR
                // =======================
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    tr("الوظائف شائعة الاستخدام", "Frequently used features"),
                    style: TextStyle(color: Colors.white, fontSize: 16),
                  ),
                ),

                const SizedBox(height: 16),

                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    roomMenuItem(Icons.flag, tr("مركز الفعاليات", "Events"), Colors.amber, () {
                      Navigator.pop(context);
                      _openEventsCenter(this.context);
                    }),
                    roomMenuItem(Icons.backpack, tr("حقيبة الظهر", "Bag"), Colors.lightBlueAccent, () {
                      Navigator.pop(context);
                      _openBackpackSheet(this.context);
                    }),
                  ],
                ),



                const SizedBox(height: 16),

                // A12 — "تنقل إجراءات الغرفة جوه إعدادات الغرفة". These
                // controls used to sit open in the main menu, which is what
                // the room cup now occupies in the header. One entry here,
                // the controls themselves one level down.
                if (isAdmin) ...[
                  roomMenuItem(Icons.tune, tr("إعدادات الغرفة", "Room settings"), Colors.white70, () {
                    Navigator.pop(context);
                    _openRoomSettingsSheet(this.context);
                  }),
                  const SizedBox(height: 22),
                ],

                const SizedBox(height: 22),

                // =======================
                // ⚙️ MAIN GRID (LIKE IMAGE)
                // =======================
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    tr("الوظائف الأساسية", "Basic features"),
                    style: TextStyle(color: Colors.white, fontSize: 16),
                  ),
                ),

                const SizedBox(height: 16),

                GridView.count(
                  shrinkWrap: true,
                  crossAxisCount: 5,
                  mainAxisSpacing: 18,
                  crossAxisSpacing: 10,
                  // 0.75 gave an 85.5dp tile, but a two-line Arabic label needs
                  // ~91dp (56 icon + 6 gap + 2 lines) — that 5.5dp shortfall was
                  // the "BOTTOM OVERFLOWED BY 5.5 PIXELS" banner on the sheet.
                  childAspectRatio: 0.62,
                  physics: const NeverScrollableScrollPhysics(),
                  children: [

                    roomMenuItem(Icons.music_note, tr("موسيقى", "Music"),
                        _musicOn ? Colors.greenAccent : Colors.white70, () {
                          Navigator.pop(context);
                          _openMusicSheet();
                        }),

                    roomMenuItem(Icons.hearing, tr("تقليل الضوضاء", "Noise reduction"),
                        _noiseReduction ? Colors.greenAccent : Colors.white70, () {
                          Navigator.pop(context);
                          _toggleNoiseReduction();
                        }),

                    roomMenuItem(Icons.volume_up, tr("مستوى الصوت", "Volume"), Colors.white70, () {
                      Navigator.pop(context);
                      _openVolumeDialog(this.context);
                    }),

                    // SPEC52 #3 — no speaker toggle: audio routing is automatic.

                    // A11 — record the screen WITH sound. The phone's own
                    // recorder cannot capture the room, so the app does it.
                    if (ScreenRecordService.instance.supported)
                      roomMenuItem(
                          _isScreenRecording
                              ? Icons.stop_circle
                              : Icons.fiber_manual_record,
                          _isScreenRecording ? tr("إيقاف التسجيل", "Stop recording") : tr("تسجيل الشاشة", "Screen recording"),
                          _isScreenRecording ? Colors.redAccent : Colors.white70,
                          () async {
                        Navigator.pop(context);
                        await _toggleScreenRecording();
                      }),

                    roomMenuItem(Icons.multitrack_audio, tr("مؤثرات صوتية", "Sound effects"), Colors.white70, () {
                      Navigator.pop(context);
                      _openSoundEffectsDialog(this.context);
                    }),

                    roomMenuItem(Icons.mic, tr("ميكروفون", "Microphone"), Colors.white70, () async {
                      Navigator.pop(context);
                      await _toggleMicFromMenu();
                    }),

                    roomMenuItem(Icons.share, tr("مشاركة الغرفة", "Share room"), Colors.white70, () {
                      Navigator.pop(context);
                      _shareRoom();
                    }),

                    roomMenuItem(Icons.report, tr("إبلاغ", "Report"), Colors.white70, () {
                      Navigator.pop(context);
                      _openReportDialog(this.context);
                    }),

                    roomMenuItem(Icons.delete, tr("حذف الدردشة", "Delete chat"), Colors.white70, () {
                      Navigator.pop(context);
                      if (isAdmin) {
                        _clearRoomChat();
                      } else {
                        _showRoomSnack(tr('مسح الدردشة متاح للمسؤولين فقط', "Only admins can clear chat"), error: true);
                      }
                    }),

                    // #17-18: manual reset of the per-user 24h coin counter shown
                    // under each seat. Was buried inside the unrelated "Sound
                    // Effects" dialog, which is why the owner couldn't find it
                    // ("موضوع التصفير مش لاقيه") — it now lives as its own item
                    // here, next to the other admin actions.
                    roomMenuItem(Icons.restart_alt, tr("تصفير عدّاد الكوينزات", "Reset coin counters"), Colors.orangeAccent, () async {
                      Navigator.pop(context);
                      if (!isAdmin) {
                        _showRoomSnack(tr('التصفير متاح لصاحب الغرفة أو المشرفين فقط', "Only the room owner or moderators can reset counters"), error: true);
                        return;
                      }
                      try {
                        await DioClient.dio.post('/room-admin/reset-earnings', data: {
                          'roomId': widget.roomId,
                          'room_id': widget.roomId,
                        });
                        await ref.read(roomControllerProvider(widget.roomId).notifier).refreshSeatEarnings();
                        _showRoomSnack(tr('تم تصفير العدّادات', "Counters reset"));
                      } catch (e) {
                        _showRoomSnack(tr('تعذر التصفير: $e', "Could not reset counters: $e"), error: true);
                      }
                    }),

                    roomMenuItem(Icons.settings, tr("إعدادات الصوت", "Audio settings"), Colors.white70, () {
                      Navigator.pop(context);
                      _openAudioSettingsDialog(this.context);
                    }),

                  ],
                ),

                const SizedBox(height: 10),
              ],
            ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _startLocalMic() async {
    final userId = ref.read(authStateProvider).user?.id;
    if (userId == null) return;

    final ok = await _ensureMicPermission();
    if (!ok) {
      debugPrint('❌ Mic permission denied');
      return;
    }


    debugPrint('🎧 unmute audio...');
    await _audioService.unmuteAudio();
  }



  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authStateProvider);
    final state = ref.watch(roomControllerProvider(widget.roomId));
    _detectCpPairs(state);
    final userId = auth.user?.id;

    // Step 10: when an admin force-mutes me, cut my live mic immediately.
    ref.listen(roomControllerProvider(widget.roomId), (prev, next) {
      _detectCpPairs(next);
      final me = ref.read(authStateProvider).user?.id;
      if (me == null) return;
      final wasForced = prev?.seats.values
          .any((s) => s.userId == me && s.forceMuted) ?? false;
      final isForced = next.seats.values
          .any((s) => s.userId == me && s.forceMuted);
      if (isForced && !wasForced) {
        AudioController.instance.setMicEnabled(false);
        if (_audioReady) _audioService.muteAudio();
        _showRoomSnack(tr('تم كتمك من قبل المشرف', "You were muted by a moderator"));
      }
    });

    final room = ref.watch(roomsProvider).findById(widget.roomId);
    final restOwnerId = room?.ownerId ?? room?.owner?.id ?? 0;
    final roomName = (room?.name ?? '').trim();

    final isAdmin = userId != null &&
        (userId == state.ownerId || state.adminIds.contains(userId) || userId == restOwnerId);

    // Watched here — above the minimized/PiP early-return — so the shared music
    // player stays alive (and keeps playing) even while the room is collapsed
    // into the floating bubble. Listeners need it too: this is what makes the
    // song audible to people who cannot control it.
    final chatDisabledHint = _chatDisabledHint(state, userId);
    ref.watch(roomMusicProvider(widget.roomId));

    final size = MediaQuery.of(context).size;
    final kb = MediaQuery.of(context).viewInsets.bottom;




    const bottomBarH = 64.0;
    const seatsWaveDepth = 40.0;
    const roomHorizontalPadding = 0.0;

    // Find my seat
    int? mySeatNumber;
    bool mySeatMuted = true;
    for (final seat in state.seats.values) {
      if (seat.userId != null &&
          seat.userId.toString() == userId.toString()) {
        mySeatNumber = seat.seatNumber;
        mySeatMuted = seat.isMuted || seat.forceMuted || state.mutedSeats.contains(seat.seatNumber);
        break;
      }
    }

    Widget _buildPip() {
      final state = ref.watch(roomControllerProvider(widget.roomId));

      // find if I'm on a seat (for mic glow)
      final userId = ref.read(authStateProvider).user?.id;
      final onSeat = state.seats.values.any((s) => s.userId == userId);

      return Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            // ── semi-transparent full bg so taps outside work ──
            Positioned.fill(
              child: GestureDetector(
                onTap: () => setState(() => _isMinimized = false),
                child: Container(color: Colors.black.withOpacity(0.01)),
              ),
            ),

            // ── draggable pip bubble ──
            Positioned(
              left: _pipOffset.dx,
              top: _pipOffset.dy,
              child: GestureDetector(
                onPanUpdate: (d) => setState(() {
                  _pipOffset += d.delta;
                }),
                child: Material(
                  color: Colors.transparent,
                  child: Container(
                    width: 90,
                    height: 110,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      gradient: const LinearGradient(
                        colors: [Color(0xFF2A1655), Color(0xFF6B4CE6)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF6B4CE6).withOpacity(0.5),
                          blurRadius: 18,
                          spreadRadius: 2,
                        )
                      ],
                      border: Border.all(color: Colors.white.withOpacity(0.2)),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [

                        // room image
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: onSeat && !_currentSeatMuted
                                  ? Colors.greenAccent
                                  : Colors.white24,
                              width: onSeat && !_currentSeatMuted ? 2.5 : 1,
                            ),
                            image: (state.roomImageUrl ?? '').trim().isNotEmpty
                                ? DecorationImage(
                              image: appImage(state.roomImageUrl!.trim(), 48),
                              fit: BoxFit.cover,
                            )
                                : null,
                          ),
                          child: (state.roomImageUrl ?? '').trim().isEmpty
                              ? const Icon(Icons.mic, color: Colors.white, size: 22)
                              : null,
                        ),

                        const SizedBox(height: 6),

                        // room name
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Text(
                            (ref.watch(roomsProvider).findById(widget.roomId)?.name ?? 'Room').trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),

                        const SizedBox(height: 6),

                        // action row: expand + leave
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            // expand
                            GestureDetector(
                              onTap: () => setState(() => _isMinimized = false),
                              child: const Icon(Icons.open_in_full, color: Colors.white70, size: 16),
                            ),
                            // leave room
                            GestureDetector(
                              onTap: () => Navigator.of(context).pop(),
                              child: const Icon(Icons.close, color: Colors.redAccent, size: 16),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final ready = _roomReady.isCompleted;

    // Handle seat/mute changes after each build
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_currentSeatNumber != mySeatNumber || _currentSeatMuted != mySeatMuted) {
        _handleSeatChange(mySeatNumber, mySeatMuted);
      }
    });

    bool isKeyboardVisible = kb > 0;  // Check if the keyboard is visible

    final bottomMargin = size.height * 0.09; // 5% bottom margin

    final onlineCount = state.onlineUsers.length;

    // Measure the foreground bars so seats retain their space as text
    // scaling, supporters and PK change their actual heights.
    final topBars = _RoomTopBarsMeasure(
      onHeight: (height) {
        if (mounted && _topBarsHeight.value != height) _topBarsHeight.value = height;
      },
      child: Column(mainAxisSize: MainAxisSize.min, children: [
                // Header
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
                      GestureDetector(
                        onTap: _openRoomInfo,
                        child: CircleAvatar(
                        radius: 22,
                        backgroundColor: Colors.deepPurple,
                        backgroundImage: (state.roomImageUrl ?? '').trim().isNotEmpty
                            ? appImage(state.roomImageUrl!.trim(), 44)
                            : null,
                        child: (state.roomImageUrl ?? '').trim().isNotEmpty
                            ? null
                            : const Icon(Icons.mic, color: Colors.white),
                      ),
                      ),
                      const SizedBox(width: 8),
                      // SPEC52 #14 — name + ID on a glass plate, with the width
                      // the speaker / keep buttons used to take.
                      Expanded(
                        flex: 3,
                        child: SizedBox(
                          width: double.infinity,
                          child: RoomHeaderGlass(
                            name: roomName.isNotEmpty ? roomName : 'Room #${widget.roomId}',
                            idLabel: () {
                              final ownerDid = room?.owner?.publicDisplayId;
                              return (ownerDid == null || ownerDid == 0) ? null : 'ID: $ownerDid';
                            }(),
                            onTap: _openRoomInfo,
                          ),
                        ),
                      ),

                      // 2026-10-18 — "ده شكل الغرف فى بعض التليفونات": name gone, ID vertical on narrow phones.
                      Flexible(
                        flex: 5,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerEnd,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // Client 21/11 (22:19): the two top supporters go in
                              // the empty header space beside the close button;
                              // the room card stays next to the room picture and
                              // the mics move up into the row they used to take.
                              if (state.topSupporters.isNotEmpty) ...[
                                RoomTopSupporters(
                                  key: const ValueKey('room-top-supporters'),
                                  scale: 0.8,
                                  items: state.topSupporters,
                                  onTap: (user) => showUserProfileCard(
                                    userId: user.userId, username: user.name, avatarUrl: user.avatar),
                                ),
                                const SizedBox(width: 4),
                              ],
                              Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(20),
                                  onTap: () => _openUsersList(context, state),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withOpacity(0.5),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.remove_red_eye, color: Colors.white70, size: 16),
                                        const SizedBox(width: 5),
                                        Text('${state.membersCount}'),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              // #43 — "أيقونة الكأس مش موجودة في الروم". The room cup
                              // was reachable only from inside the ⋮ menu; it now has
                              // its own place in the header, and the room-actions menu
                              // it used to hide behind stays where it is.

                              // A3 — "ايقونة السماعه" on the bar itself. The toggle
                              // existed only inside the ⋮ menu, so the client saw no
                              // speaker icon in the room and reported it missing; and
                              // there was no way to see WHICH route you were on
                              // without opening the menu. Green when the loudspeaker
                              // is on, so the state reads at a glance.
                              // SPEC52 #3 — no speaker button: routing is automatic.
                              // SPEC52 #18 room mute moved next to the mic (client 7/11).
                              const SizedBox(width: 6),
                              Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(20),
                                  onTap: () => Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => SupportersBoardScreen(roomId: widget.roomId),
                                    ),
                                  ),
                                  child: Container(
                                    padding: const EdgeInsets.all(7),
                                    decoration: BoxDecoration(
                                      color: Colors.amber.withOpacity(0.22),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: const Icon(Icons.emoji_events, color: Color(0xFFFFD700), size: 16),
                                  ),
                                ),
                              ),
                              if (isAdmin) ...[
                                const SizedBox(width: 6),
                                Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(20),
                                    onTap: () => _showModerationSheet(context),
                                    child: Container(
                                      padding: const EdgeInsets.all(7),
                                      decoration: BoxDecoration(
                                        color: Colors.redAccent.withOpacity(0.25),
                                        borderRadius: BorderRadius.circular(20),
                                      ),
                                      child: const Icon(Icons.gavel, color: Colors.white, size: 16),
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(width: 8),

                              // SPEC52 #13 — one X: «مغادرة» or «احتفاظ» (the
                              // separate keep/PiP button is gone).
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                                icon: const Icon(Icons.close, color: Colors.white),
                                onPressed: _confirmExit,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),


                // Wins sit directly below the header, above every mic.
                LuckyWinBanner(
                  socket: _giftSocket,
                  roomId: widget.roomId,
                  myUserId: userId,
                  onMyWin: () async {
                    await ref.read(authStateProvider.notifier).refreshUser();
                    final u = ref.read(authStateProvider).user;
                    final coins = u?.coinsBalance ?? u?.coins;
                    if (coins != null) GiftPickerSheet.liveBalance.value = coins;
                  },
                ),

                // SPEC52 #39 — real game wins of people in this room.
                RoomGameWinStrip(key: const ValueKey('room-win-strip'), roomId: widget.roomId),
                // SPEC52 #29 — A VS B, scores, countdown while a PK runs.
                ValueListenableBuilder<Set<String>>(
                  valueListenable: LiveKitVoiceEngine().activeSpeakerIdentities,
                  builder: (context, speakers, _) => RoomPkBar(
                  key: const ValueKey('room-pk-bar'),
                  roomId: widget.roomId,
                  onGift: () => _openGiftSheet(context),
                  onToggleMute: mySeatNumber != null ? _toggleMicFromMenu : null,
                  muted: mySeatMuted,
                  // Open only when on a mic that is neither self- nor admin-muted;
                  // the other room's player (room-vs-room PK) isn't ours to know.
                  micOn: (id) {
                    for (final e in state.seats.entries) {
                      if (e.value.userId == id) return
                          !e.value.forceMuted && !e.value.isLocked &&
                          !state.lockedSeats.contains(e.key) && !state.mutedSeats.contains(e.key) &&
                          (!e.value.isMuted || speakers.contains(id.toString()));
                    }
                    return state.onlineUsers.containsKey(id) ? false : null;
                  },
                  onSupport: (id, name, avatar) => _openGiftSheetToUser(
                      context, _Recipient(id: id, name: name, avatarUrl: avatar)),
                )),

      ]),
    );

    final screen = _isMinimized ? _buildPip() : Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: Colors.black,
      body: SafeArea(
        bottom: false,
        child: Stack(
          key: _overlayKey,
          children: [
            // ===== Background image =====
            if ((state.roomBackgroundUrl ?? '').trim().isEmpty)
              Positioned.fill(child: Image.asset(
                'assets/images/room/room_bg_cosmic.png', fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox.shrink(),
              )),
            // An animated background repaints only itself.
            if ((state.roomBackgroundUrl ?? '').trim().isNotEmpty)
              Positioned.fill(
                child: RepaintBoundary(child: Builder(builder: (context) {
                  // Full-screen, so decode at screen width and no more — an
                  // uploaded 1080p (or larger) background, animated or not,
                  // otherwise becomes screen-size textures per frame anyway
                  // but the decode itself was at the source size.
                  final mq = MediaQuery.of(context);
                  final w = (mq.size.width * mq.devicePixelRatio).round();
                  return AppNetworkImage(
                    state.roomBackgroundUrl!.trim(),
                    fit: BoxFit.cover,
                    cacheWidth: w.clamp(360, 1080),
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  );
                })),
              ),

            if (_showGlow)
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 300),
                    opacity: _showGlow ? 0.6 : 0,
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          colors: [
                            _glowColor.withOpacity(0.8),
                            Colors.transparent,
                          ],
                          radius: 0.8,
                        ),
                      ),
                    ),
                  ),
                ),
              ),


            // مركبة الدخول is NOT drawn here any more — it used to sit under
            // the dark overlay and under the seats, so the vehicle played
            // behind the mics. It is now one of the last children of this
            // Stack, next to the gift flight overlay
            // ("خلي مركبة الدخول من فوق زي الهديه ... تغطي علي المايكات عادي").

            // dark overlay
            Positioned.fill(
              child: IgnorePointer(
                child: Container(color: Colors.black.withOpacity(0.45)),
              ),
            ),



            // ===== Main content =====
            Column(
              children: [
                ValueListenableBuilder<double>(
                  valueListenable: _topBarsHeight,
                  builder: (_, height, __) => SizedBox(height: height),
                ),

                // The CP list moved out of the room to the home screen, above the
                // rooms (client @390/@427: «ال cp مكانه مش في الغرفه خالص»).

                // ✅ Seats area NOT full screen (fixed height)
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(bottom: bottomBarH + 10 + _navInset),
                    child: RoomSeatsChatLayout(
                      seatCount: state.seatCount,
                      seats: Stack(
                        key: _roomSeatsKey,
                        // The rail may run past a one-row seats box.
                        clipBehavior: Clip.none,
                        children: [
                          Positioned.fill(
                            child: ClipRect(
                    child: Padding(
                      // SPEC52 #19/#27 — a narrow left gutter holds the
                      // PK › rocket › games rail, so it never covers a mic.
                      padding: const EdgeInsets.only(
                        left: roomHorizontalPadding,
                        right: roomHorizontalPadding,
                        bottom: seatsWaveDepth,
                      ),
                      child: SeatsGrid(
                        scrollable: false,
                        seats: state.seats,
                        seatCount: state.seatCount,
                        seatKeys: _seatKeys,
                        myUserId: userId ?? 0,
                        isAdmin: isAdmin,
                        lockedSeats: state.lockedSeats,
                        mutedSeats: state.mutedSeats,
                        ownerId: state.ownerId,
                        adminIds: state.adminIds,
                        seatEarnings: state.seatEarnings24h,
                        cpLinks: state.cpLinks,
                          onSeatTap: (seatNumber, seat) {
                            _onSeatTap(context, seatNumber, seat, userId ?? 0, isAdmin);
                          }
                      ),
                    ),
                  ),
                          ),
                        ],
                      ),
                      chat: RoomChatPanel(
                    effectsViewportKey: _effectsViewportKey,
                    onEffectsLayout: () { if (mounted) _effectsLayout.value++; },
                    roomId: widget.roomId,
                    // هدايا الحظ: the app-wide winners ticker lives with the
                    // messages. Tap → the winner's card (متابعة / رسالة / مسار).
                    tabsTrailing: const AgencyBell(),
                    // Lucky wins are lines IN the feed that scroll with the
                    // messages; the fixed ticker above them covered the chat
                    // (client 11/11 01:12 «بلع التيكست»).
                    giftSocket: _giftSocket,
                    // Tapping a writer's name opens the room's own profile
                    // card, not a separate screen.
                    onUserTap: (uid, name, {level, vipLevel, displayId, avatarUrl}) =>
                        showUserProfileCard(
                          userId: uid,
                          username: name,
                          level: level,
                          vipLevel: vipLevel,
                          displayId: displayId,
                          avatarUrl: avatarUrl,
                        ),
                  ),
                    ),
                  ),
                ),
              ],
            ),

            // Client: «نقل ايقونة ال pk وايقونة الالعاب تحت خالص فوق مربعات
            // الاعدادات وتحط فوقهم ايقونة الصاروخ» — bottom-left, over the
            // chat's left edge, never over a mic. Hidden while typing.
            if (kb == 0 && !_showChatPanel)
              Positioned(
                left: 6,
                bottom: _bottomBarH + 18 + _navInset,
                child: RoomLeftRail(
                  onGames: () => _openGamesSheet(context),
                  gamesIcon: Image.asset('assets/images/room/btn_games.png',
                      width: 46, height: 46, fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => const Icon(Icons.sports_esports_rounded,
                          color: Colors.greenAccent, size: 30)),
                  pk: RoomPkButton(
                    roomId: widget.roomId,
                    canStart: isAdmin,
                    seated: {
                      for (final s in state.seats.values)
                        if (s.userId != null) s.userId!: s.username ?? 'User #${s.userId}',
                    },
                  ),
                  rocket: RoomRocketButton(roomId: widget.roomId),
                ),
              ),

            if (_showChatPanel)
              Positioned(
                left: 8,
                right: 8,
                bottom: kb > 0 ? kb : _bottomBarH + 6 + _navInset,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: Row(
                    children: [
                      // صور في شات الروم — pick, upload, send. The server
                      // decides the VIP bar; a refusal comes back as a snack.
                      // SPEC52 #20 — animated emoji over my mic.
                      IconButton(
                        icon: const Icon(Icons.emoji_emotions_outlined, color: Color(0xFFFFD54F)),
                        tooltip: tr('إيموجي متحرك', "Animated emoji"),
                        onPressed: () {
                          if (_currentSeatNumber == null) {
                            _showRoomSnack(tr('اصعد على المايك لإرسال الإيموجي', "Join a mic to send emoji"), error: true);
                            return;
                          }
                          RoomEmojiPicker.show(context, onPick: (e) {
                            Navigator.of(context).maybePop();
                            SocketService().emit('room_emoji_send', {'roomId': widget.roomId, 'emojiId': e.id});
                          });
                        },
                      ),
                      // SPEC52 #17 — "إرسال صورة كهدية": shown, locked or
                      // hidden according to the owner's Image Gift min VIP.
                      if (_imageGiftAllowed || _imageGiftMode != 'hide')
                        IconButton(
                          icon: _sendingRoomImage
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white70))
                              : Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    Icon(Icons.image_outlined,
                                        color: _imageGiftAllowed ? Colors.white70 : Colors.white30),
                                    if (!_imageGiftAllowed)
                                      const Positioned(
                                        right: -4,
                                        bottom: -4,
                                        child: Icon(Icons.lock, size: 12, color: Color(0xFFFFD54F)),
                                      ),
                                  ],
                                ),
                          tooltip: tr('صورة', "Image"),
                          onPressed: _sendingRoomImage || chatDisabledHint != null
                              ? null
                              : (_imageGiftAllowed
                                  ? _pickAndSendRoomImage
                                  : () => _showRoomSnack(tr('إرسال الصور متاح لـ VIP $_imageGiftMinVip فأعلى', "Sending images requires VIP $_imageGiftMinVip or higher"), error: true)),
                        ),
                      Expanded(
                        child: TextField(
                          enabled: chatDisabledHint == null,
                          controller: _externalTextController,
                          focusNode: _topChatFocus,
                          autofocus: true,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) {
                            _sendText();
                            _closeChat();
                          },
                          style: const TextStyle(color: Colors.white),
                          decoration: InputDecoration(
                            hintText: chatDisabledHint ?? tr('اكتب رسالتك...', "Type your message..."),
                            hintStyle: TextStyle(color: Colors.white54),
                            border: InputBorder.none,
                          ),
                        )
                      ),
                      IconButton(
                        icon: const Icon(Icons.send, color: Colors.white),
                          onPressed: chatDisabledHint != null ? null : () {
                            _sendText();

                            _closeChat();

                            // ✅ ADD THIS
                            _topChatFocus.unfocus();

                            // ✅ AND THIS (optional but cleaner)
                            setState(() {
                              _showChatPanel = false;
                            });
                          }
                      )
                    ],
                  ),
                ),
              ),

            // ===== Bottom bar =====
            // ===== NEW MODERN BOTTOM BAR =====
            Align(
              alignment: Alignment.bottomCenter,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                  child: SizedBox(
                      height: 52,
                      child: Row(
                      children: [

                        // Client 7/11 01:54: the animated-emoji icon sits
                        // right next to the text bar (the bar may shrink).
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                          icon: const Icon(Icons.emoji_emotions_outlined, color: Color(0xFFFFD54F), size: 24),
                          tooltip: tr('إيموجي متحرك', "Animated emoji"),
                          onPressed: () {
                            if (_currentSeatNumber == null) {
                              _showRoomSnack(tr('اصعد على المايك لإرسال الإيموجي', "Join a mic to send emoji"), error: true);
                              return;
                            }
                            RoomEmojiPicker.show(context, onPick: (e) {
                              Navigator.of(context).maybePop();
                              SocketService().emit('room_emoji_send', {'roomId': widget.roomId, 'emojiId': e.id});
                            });
                          },
                        ),
                        Expanded(
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(100),
                              onTap: chatDisabledHint != null ? null : () {
                                setState(() {
                                  _showChatPanel = true;
                                });

                                // 🔥 FORCE rebuild + focus properly
                                WidgetsBinding.instance.addPostFrameCallback((_) {
                                  _topChatFocus.requestFocus();
                                });
                              },
                              child: Container(
                                height: 36,
                                margin: EdgeInsets.symmetric(horizontal: size.width < 380 ? 4 : 8),
                                padding: EdgeInsets.symmetric(horizontal: size.width < 380 ? 4 : 12),
                                decoration: BoxDecoration(
                                  color: Colors.deepPurple.withOpacity(0.35),
                                  borderRadius: BorderRadius.circular(100),
                                  border: Border.all(
                                    color: Colors.deepPurpleAccent,
                                    width: 1.5,
                                  ),
                                ),
                                alignment: Alignment.centerLeft,
                                child: Row(
                                  children: [
                                    Icon(Icons.chat_bubble_outline,
                                        color: Colors.white54, size: 18),
                                    if (size.width >= 380) const SizedBox(width: 6),
                                    if (size.width >= 380) Flexible(
                                      child: Text(
                                        chatDisabledHint ?? tr("تكلم  ...", "Speak..."),
                                        maxLines: 1,
                                        softWrap: false,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(color: Colors.white54),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        // 🎁 GIFT
                        GestureDetector(
                          onTap: () {
                            final auth = ref.read(authStateProvider);
                            final me = auth.user;
                            if (me == null) return;
                            // SPEC52 #16 — seats (me included, with my seat), the
                            // absent owner's seat, then everyone else online.
                            final list = _giftRecipients();
                            _showRoomGiftPicker(
                              context,
                              repository: _giftRepository,
                              recipients: list,
                              roomId: widget.roomId,
                              balance: me.coinsBalance ?? me.coins ?? 0,
                              onBalanceChanged: (_) {},
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: _roomArt('btn_gift.png',
                              const Icon(Icons.card_giftcard, color: Colors.purpleAccent)),
                          ),
                        ),

                        Consumer(
                          builder: (context, ref, _) {
                            final unread = ref.watch(unreadCountProvider);

                            return GestureDetector(
                              onTap: () {
                                _openMessagesSheet(context);
                              },
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  const Icon(Icons.message, color: Colors.white),

                                  if (unread > 0)
                                    Positioned(
                                      right: -6,
                                      top: -6,
                                      child: Container(
                                        padding: const EdgeInsets.all(4),
                                        decoration: BoxDecoration(
                                          color: Colors.red,
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                                        child: Text(
                                          unread > 99 ? '99+' : '$unread',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            );
                          },
                        ),

                        if (isAdmin)
                          Badge(
                            isLabelVisible: state.micQueue.isNotEmpty,
                            label: Text('${state.micQueue.length}'),
                            child: IconButton(
                              tooltip: tr('طلبات المايك', 'Mic requests'),
                              onPressed: _openMicRequests,
                              icon: const Icon(Icons.record_voice_over, color: Colors.white),
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        if (_currentSeatNumber != null)
                          GestureDetector(
                            onTap: _toggleMicFromMenu,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              child: Icon(
                                _currentSeatMuted ? Icons.mic_off : Icons.mic,
                                color: _currentSeatMuted ? Colors.red : Colors.greenAccent,
                              ),
                            ),
                          ),

                        // Client 7/11: room mute sits next to the mic.
                        IconButton(
                          tooltip: tr('كتم صوت الغرفة', 'Mute room'),
                          visualDensity: VisualDensity.compact,
                          onPressed: _toggleRoomMute,
                          icon: Icon(
                            _roomMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                            color: _roomMuted ? Colors.redAccent : Colors.white,
                          ),
                        ),

                        GestureDetector(
                          onTap: () {
                            _openMoreMenu(context); // 👈 we create this next
                          },
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 10),
                            child: Icon(
                              Icons.grid_view_rounded, // 🔥 THIS IS THE SAME STYLE
                              color: Colors.white,
                              size: 26,
                            ),
                          ),
                        ),

                      ],
                    )
                  )
                ),
              ),
            ),

            // ===== مركبة الدخول — same layer as the gifts, above the mics =====
// ===== Seat video overlay =====
            // Client 10/11 16:00: the entrance plays at its own size over the
            // whole screen (a half clip on the bottom half rising up, a full
            // clip full screen). It used to be clipped to below the top-bars
            // block and cropped with BoxFit.cover — about two thirds of the
            // screen. The bars are painted after this, so they stay on top.
            if (_showSeatVideo && _seatVideoController != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 400),
                    opacity: _showSeatVideo ? 1 : 0,
                    child: AsUploadedVideo(
                      size: _seatVideoController!.value.size,
                      child: VideoPlayer(_seatVideoController!),
                    ),
                  ),
                ),
              ),

            // ===== SPEC52 #47: reconnect cycle failed → banner + retry =====
            Positioned(
              top: 70,
              left: 12,
              right: 12,
              child: ValueListenableBuilder<bool>(
                valueListenable: SocketService().gaveUp,
                builder: (_, gaveUp, __) => !gaveUp
                    ? const SizedBox.shrink()
                    : Material(
                        color: const Color(0xEEB71C1C),
                        borderRadius: BorderRadius.circular(14),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          child: Row(
                            children: [
                              const Icon(Icons.wifi_off_rounded, color: Colors.white, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(tr('انقطع الاتصال — مايكك محفوظ لمدة 5 دقائق', "Disconnected — your mic is reserved for 5 minutes"),
                                    style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                              ),
                              TextButton(
                                onPressed: () => SocketService().retryNow(),
                                child: Text(tr('إعادة المحاولة', "Retry"), style: TextStyle(color: Colors.white)),
                              ),
                            ],
                          ),
                        ),
                      ),
              ),
            ),

            // ===== SPEC52 #20: animated emoji over the sender's mic =====
            Positioned.fill(
              child: RoomEmojiLayer(
                roomId: widget.roomId,
                resolveSeat: _getSeatPosition,
              ),
            ),

            // ===== Gift overlay (above seats, below the bars painted later).
            // Full screen, not clipped under the top bars (client 10/11 16:00).
            Positioned.fill(
              child: RoomSoundScope(
                settings: _soundSettings,
                child: GiftAnimationOverlay(
                socket: _giftSocket,
                resolvePosition: _getSeatPositionByUser,
                bannersTop: _foregroundBarsHeight,
              )),
            ),

            // Keyed: these appear and disappear, and an unkeyed Positioned
            // inserted before the bars below made Flutter rebuild the bars
            // from scratch — the PK box vanished for whoever sent a gift
            // (the combo circle shows up only for the sender).
            if (_cpMicPair != null)
              Positioned.fill(key: const ValueKey('room-cp-mic'),
                child: IgnorePointer(child: Center(child: _cpMicCard()))),
            if (_comboLeft > 0)
              // Client 7/11 20:17/21:06: bigger, never over the bar below.
              // Bottom right, clear of the gift flights' bottom-centre start.
              Positioned(key: const ValueKey('room-combo'), right: 14, bottom: _bottomBarH + 10 + _navInset,
                child: _comboCircle()),

            // Bars paint above every room effect. SafeArea already offsets
            // this Stack; the Column lays the entrance below the actual bars.
            Positioned(
              key: const ValueKey('room-top-bars'),
              top: 0, left: 0, right: 0,
              child: _RoomTopBarsMeasure(
                onHeight: (height) {
                  if (mounted && _foregroundBarsHeight.value != height) {
                    _foregroundBarsHeight.value = height;
                  }
                },
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  topBars,
                  RoomGiftAnnouncementText(socket: _giftSocket, roomId: widget.roomId),
                  EntranceBannerLayer(roomId: widget.roomId),
                ]),
              ),
            ),

            // Big-gift (cross-room) bar: back at the very top of the room, above
            // the header (client 21/11 «شريط الهدايا الكبيرة كان فوق»).
            Positioned.fill(
              key: const ValueKey('room-broadcast-top'),
              child: Stack(children: [BroadcastBannerLayer(socket: _giftSocket)]),
            ),

            // ===== Music control bar — draggable, only for owner/admins, and
            // only while the room is actually playing something. =====
            MusicPlayerBar(
              roomId: widget.roomId,
              canControl: isAdmin,
              myUserId: userId ?? 0,
            ),
          ],
        ),
      ),
    );
    // Font scaling and narrow screens are handled app-wide by AppScale.
    // SPEC52 #13 — the phone's Back keeps the room (retain), it never leaves.
    // Sheets/dialogs are their own routes and close first, as usual.
    return PopScope(
      canPop: _isMinimized,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _retainRoom();
      },
      child: screen,
    );
  }


  /// Handle seat changes to initialize or dispose audio and emit socket events.
  Future<void> _handleSeatChange(int? newSeatNumber, bool newMuted) async {
    final prevSeat = _currentSeatNumber;

    final userId = ref.read(authStateProvider).user?.id;
    if (userId == null) return;


    final prevMuted = _currentSeatMuted;

    // Update tracking FIRST to prevent duplicate async calls on rebuilds
    _currentSeatNumber = newSeatNumber;
    _currentSeatMuted = newMuted;

    debugPrint('🎧 seatChange room=${widget.roomId} prevSeat=$prevSeat prevMuted=$prevMuted -> newSeat=$newSeatNumber newMuted=$newMuted');

// Sit down (with mic permission)
    if (prevSeat == null && newSeatNumber != null) {



      final ok = await _ensureMicPermission();
      if (!ok || !mounted) {
        if (!ok) debugPrint('❌ Mic permission denied');
        return;
      }

      if (prevSeat == null && newSeatNumber != null) {
        if (!_audioReady) {
          await _audioService.initialize(
            roomId: widget.roomId,
            userId: userId,
            listenOnly: true, // ✅ listen-only before taking a seat
          );
          _audioReady = true;
        }
        // The seat may have been left, or the room, while the engine started.
        if (!mounted) return;

        // NOTE: no mute/unmute here. Until goLive() below there is no capture
        // at all (the room is joined listen-only), so both calls were no-ops —
        // and goLive then unmuted unconditionally, which put a muted seat on
        // the air. The seat's state is passed to goLive instead.

        // Step 5: seated speaker — report perfect-mic status to the room.
        SocketService().reportMicStatus(
          roomId: widget.roomId,
          ok: _audioService.micHealthy,
        );

        // A23 — from here on the user holds a mic. Android cuts microphone
        // capture for a backgrounded process unless a foreground service of
        // type `microphone` is running, which is why "الاحتفاظ بالغرفة" kept
        // the seat but dropped the audio. Starting it here (and stopping it on
        // leave, below) is what makes backgrounding behave "كأنه لم يخرج من
        // الروم إطلاقاً".
        unawaited(RoomAudioKeepAlive.instance.start(
          roomName: ref.read(roomsProvider).findById(widget.roomId)?.name,
          onMic: true,
        ));

        // A2 — now, and only now, capture the microphone and start sending.
        // Awaited: "مع دخولي الغرفه الصوت يشتغل في نفس اللحظه" — the VAD below
        // has to see the real capture, not the null one it used to start on.
        await _audioService.goLive(muted: newMuted);
        if (!mounted) return;
        ref.read(roomControllerProvider(widget.roomId).notifier).syncRealMute();

        // A10 — "المتكلم على المايك يظهر حوله دائرة متحركة". The detector only
        // runs while this user actually holds a mic; it was never switched on
        // at all before, which is why the ring never appeared for anyone (the
        // room learns who is talking from each speaker's own report).
        _audioService.enableVAD();

        return;
      }

    }


// Leave seat
    if (prevSeat != null && newSeatNumber == null) {
      // A2 — back to listen-only: stop transmitting, keep hearing the room.
      await _audioService.goListenOnly();
      // No mic, no ring, no detector.
      _audioService.disableVAD();
      // Still in the room (A1 keeps the service for every member), just not on
      // a mic any more: the notification must stop saying so.
      unawaited(RoomAudioKeepAlive.instance.start(
        roomName: ref.read(roomsProvider).findById(widget.roomId)?.name,
      ));
      return;
    }


    if (prevSeat != null && newSeatNumber != null && prevSeat != newSeatNumber) {
      ref.read(roomControllerProvider(widget.roomId).notifier).syncRealMute();
    }

    // Still seated: publish the real result after capture has stopped/restarted.
    if (newSeatNumber != null && prevMuted != newMuted) {
      if (newMuted) {
        await _audioService.muteAudio();
      } else {
        await _audioService.unmuteAudio();
      }
      if (mounted && _currentSeatNumber == newSeatNumber && _currentSeatMuted == newMuted) {
        ref.read(roomControllerProvider(widget.roomId).notifier).syncRealMute();
      }
    }
  }

  void _openGiftSheetToUser(BuildContext context, _Recipient r) {
    final auth = ref.read(authStateProvider);
    if (auth.user == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('سجّل الدخول أولاً', 'Login first'))),
      );
      return;
    }
    // Pre-selected user first, then the seats / owner / others (SPEC52 #16).
    final list = _giftRecipients(firstId: r.id, firstName: r.name, firstAvatar: r.avatarUrl);

    _showRoomGiftPicker(
      context,
      repository: _giftRepository,
      recipients: list,
      initialRecipientIds: [r.id],
      roomId: widget.roomId,
      balance: auth.user?.coinsBalance ?? auth.user?.coins ?? 0,
      onBalanceChanged: (_) {},
    );
  }


  Future<void> _openDirectChat(_Recipient r) async {
    if (!mounted) return;

    final convo = await MessageRepository().getOrCreateConversation(r.id);
    if (!mounted) return;

    Navigator.of(context).pushNamed(
      '/chat',
      arguments: {
        'conversationId': convo.conversationId, // ✅ IMPORTANT
        'partnerId': convo.partnerId,
        'partnerName': convo.partnerName,
      },
    );
  }

  void _openMessageSheetToUser(BuildContext context, _Recipient r) {
    final ctrl = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) {
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
          child: Container(
            decoration: const BoxDecoration(
              color: Color(0xFF0F0F12),
              borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
            ),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 46,
                    height: 5,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                  const SizedBox(height: 10),

                  Row(
                    children: [
                      CircleAvatar(
                        radius: 16,
                        backgroundImage: r.avatarUrl != null ? appImage(r.avatarUrl!, 32) : null,
                        child: r.avatarUrl == null
                            ? const Icon(Icons.person, color: Colors.white, size: 18)
                            : null,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Message to ${r.name}',
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 12),

                  TextField(
                    controller: ctrl,
                    autofocus: true,
                    style: const TextStyle(color: Colors.white),
                    maxLines: 3,
                    minLines: 1,
                    decoration: InputDecoration(
                      hintText: 'Type message...',
                      hintStyle: const TextStyle(color: Colors.white54),
                      filled: true,
                      fillColor: Colors.white10,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: const BorderSide(color: Colors.white24),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: const BorderSide(color: Colors.white24),
                      ),
                    ),
                  ),

                  const SizedBox(height: 12),

                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          icon: const Icon(Icons.send),
                          label: Text(tr('إرسال', 'Send')),
                          onPressed: () async {
                            final text = ctrl.text.trim();
                            if (text.isEmpty) return;

                            Navigator.pop(context);

                            // ✅ IMPORTANT:
                            // You MUST wire this to YOUR chat/socket method.
                            // This dynamic call will compile even if you rename methods.
                            try {
                              // Option A (if you already have something similar)
                              (ref.read(roomControllerProvider(widget.roomId).notifier) as dynamic)
                                  .sendRoomMessage(toUserId: r.id, message: text);
                            } catch (_) {
                              try {
                                // Option B (if SocketService has a chat emit method)
                                (SocketService() as dynamic).sendRoomMessage(
                                  roomId: widget.roomId,
                                  toUserId: r.id,
                                  message: text,
                                );
                              } catch (e) {
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Wire message send method first: $e')),
                                  );
                                }
                              }
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Opens the SAME profile card the seats use, for someone who is only in the
  /// chat. Tapping a name used to push a whole screen (or nothing at all); the
  /// point is to look at a writer and moderate him without leaving the room —
  /// "اظهار صفحته لطرده قبل صعود المايك".
  ///
  /// If the user happens to be seated, his real seat is used so the seat-only
  /// controls still apply; otherwise a seatless stand-in carries just his
  /// identity and `seatNumber: -1` hides those controls.
  /// A20 — [level], [vipLevel] and [displayId] are what the CALLER knows about
  /// this user. A tap from the chat carries them on the message; a tap on a
  /// seat does not need them, because the seat itself has them. Without this
  /// the card synthesised a blank seat for anyone not sitting on one, and a
  /// chat-only user opened as "LV 0", no VIP chip, and the internal row id.
  void showUserProfileCard({
    required int userId,
    String? username,
    String? avatarUrl,
    int? level,
    int? vipLevel,
    int? displayId,
  }) {
    if (userId <= 0) {
      _showRoomSnack(tr('تعذّر فتح ملف هذا المستخدم', "Could not open this user's profile"));
      return;
    }
    final state = ref.read(roomControllerProvider(widget.roomId));
    final myId = ref.read(authStateProvider).user?.id ?? 0;
    final isAdmin = myId == state.ownerId || state.adminIds.contains(myId);

    SeatData? seated;
    for (final s in state.seats.values) {
      if (s.userId == userId) {
        seated = s;
        break;
      }
    }

    final seat = seated ??
        SeatData(
          seatNumber: -1,
          userId: userId,
          username: username,
          avatarUrl: avatarUrl,
          // A20 — what the caller knew, not zeros. `level: 0` rendered as
          // "LV 0", which is not a level anybody has.
          level: level ?? 1,
          vipLevel: vipLevel ?? 0,
          displayId: displayId,
          isMuted: true,
          isLocked: false,
        );

    if (seated != null) {
      _onSeatTap(context, seat.seatNumber, seat, myId, isAdmin);
      return;
    }
    // SPEC52 #33 — a name tapped in the chat (not on a mic): read the live
    // public profile first, so the card always shows the real picture, frame,
    // VIP, level, ID and name colour — not whatever the message carried.
    unawaited(() async {
      SeatData resolved = seat;
      try {
        final res = await DioClient.dio.get('/users/$userId').timeout(const Duration(seconds: 4));
        final u = (res.data is Map ? res.data['user'] : null) as Map?;
        if (u != null) {
          resolved = seat.copyWith(
            username: (u['name'] ?? seat.username)?.toString(),
            avatarUrl: (u['avatarUrl'] ?? seat.avatarUrl)?.toString(),
            avatarFrameUrl: u['avatarFrameUrl']?.toString(),
            level: (u['level'] as num?)?.toInt() ?? seat.level,
            vipLevel: (u['vipLevel'] as num?)?.toInt() ?? seat.vipLevel,
            displayId: (u['displayId'] as num?)?.toInt() ?? seat.displayId,
            nameColor: u['nameColor']?.toString(),
          );
        }
      } catch (_) {/* open with what we know */}
      if (!mounted) return;
      _onSeatTap(context, resolved.seatNumber, resolved, myId, isAdmin);
    }());
  }

  /// Show seat actions for admins/occupants
  void _onSeatTap(
      BuildContext context,
      int seatNumber,
      SeatData seat,
      int myUserId,
      bool isAdmin,
      ) {

    debugPrint("👉 SEAT FRAME URL: ${seat.avatarFrameUrl}");

    final isLocked = ref.read(roomControllerProvider(widget.roomId)).lockedSeats.contains(seatNumber);

    if (seat.userId == null && isLocked && !isAdmin) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('هذا المقعد مقفول 🔒', 'This seat is locked 🔒'))),
      );
      return;
    }

    // ==========================
    // EMPTY SEAT → TAKE SEAT
    // ==========================

    if (seat.userId == null) {
      final live = ref.read(roomControllerProvider(widget.roomId));
      final roomAdmin = myUserId == live.ownerId || live.adminIds.contains(myUserId);
      if (live.micRequestRequired && !roomAdmin) {
        _confirmMicRequest(myUserId);
        return;
      }

      // NOTE: compute whether the tapper is already seated BEFORE the admin
      // shortcut, so a seated admin/owner can still move to the empty seat.
      // (Previously admins were routed straight to the lock/mute sheet and
      // could never move — that was #10 "seat move option doesn't work".)
      int? myCurrentSeat;
      final state = ref.read(roomControllerProvider(widget.roomId));

      for (final s in state.seats.values) {
        if (s.userId != null &&
            s.userId.toString() == myUserId.toString()) {
          myCurrentSeat = s.seatNumber;
          break;
        }
      }

      // Admin/owner → full seat controls (lock / mute / invite / sit / move).
      // This must come BEFORE the move-only sheet so admins don't lose access
      // to the moderation options (that regression was #11/#12 not opening).
      if (isAdmin) {
        _showEmptySeatAdminSheet(context, seatNumber, myCurrentSeat: myCurrentSeat);
        return;
      }

      // ==========================
      // 🟣 USER ALREADY ON SEAT → SHOW SIMPLE MODAL
      // ==========================
      if (myCurrentSeat != null) {

        showModalBottomSheet(
          context: context,
          backgroundColor: const Color(0xFF2A1655),
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          ),
          builder: (_) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [

                    Text(
                      tr("تبديل مقعد الميكروفون", "Switch mic seat"),
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),

                    const SizedBox(height: 20),

                    Divider(color: Colors.white.withOpacity(0.2)),

                    const SizedBox(height: 10),

                    // ✅ CONFIRM BUTTON
                    TextButton(
                      onPressed: () {
                        Navigator.pop(context);

                        ref.read(roomControllerProvider(widget.roomId).notifier)
                            .moveSeat(
                          fromSeat: myCurrentSeat!,
                          toSeat: seatNumber,
                        );
                      },
                      child: Text(
                        tr("تأكيد", "Confirm"),
                        style: TextStyle(color: Colors.greenAccent),
                      ),
                    ),

                    // ❌ CANCEL (no movement)
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(
                        tr("إلغاء", "Cancel"),
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 15,
                        ),
                      ),
                    ),

                  ],
                ),
              ),
            );
          },
        );

        return;
      }

      // ==========================
      // 🟢 USER NOT SEATED → TAKE SEAT
      // ==========================
      ref.read(roomControllerProvider(widget.roomId).notifier)
          .takeSeat(seatNumber: seatNumber);

      return;
    }

    final isMine = seat.userId == myUserId;

    // The old «إرتباط» relation sheet on one's own seat is gone (client,
    // 2026-10-22/28: «طلبنا الغائه» · «ما زالت دي بتظهر»): every seat tap now
    // opens the unified profile card below.

    // ── Unified profile dialog (self / admin / regular user) ──
    // Fetched once, outside the builder, so sheet-internal rebuilds (e.g.
    // OnlineDot ticking) don't refire the request. Only real user data is
    // ever shown here — age/gender/country/agency-role/family/medals stay
    // hidden until this resolves rather than showing placeholders.
    final profileFuture = UserRepository().getUserProfile(seat.userId!);

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) {
        // Capped at 50% of the screen — this card must never take over the
        // whole view.
        final maxHeight = MediaQuery.of(context).size.height * 0.5;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Container(
          // The fox artwork is the background of the WHOLE sheet now, not just
          // the header card. BoxFit.cover fills both axes at any sheet height;
          // the gradient stays underneath so a missing asset degrades to the
          // old solid look instead of a broken-image box, and the colorFilter
          // darkens the art enough for the white text on top to stay readable.
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF1E1347), Color(0xFF2B1760), Color(0xFF1A1040)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            image: DecorationImage(
              image: const AssetImage(_profileCardBackground),
              fit: BoxFit.cover,
              onError: (_, __) {},
              colorFilter: ColorFilter.mode(
                Colors.black.withOpacity(0.45),
                BlendMode.darken,
              ),
            ),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 26),
              child: SingleChildScrollView(
                child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [

                  // HANDLE
                  Container(
                    width: 50, height: 5,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                  const SizedBox(height: 18),



                  // ── BANNER HEADER ──
                  // Artwork background + right-aligned identity block, with
                  // the avatar overlapping the top-right corner. Matches the
                  // reference card layout. When no card artwork asset exists
                  // yet the gradient below stands in for it, so the layout is
                  // final and only the image drops in later.
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        width: double.infinity,
                        height: 150,
                        // The artwork moved to the sheet background above, so
                        // this is now just a translucent panel — it keeps the
                        // identity block legible over the fox instead of
                        // repeating the image inside itself.
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(22),
                          color: Colors.black.withOpacity(0.32),
                          border: Border.all(color: Colors.white.withOpacity(0.12)),
                        ),
                        child: Padding(
                          // Right padding leaves room for the overlapping avatar.
                          padding: const EdgeInsets.fromLTRB(12, 14, 100, 12),
                          child: Column(
                            // The app runs RTL, so `start` is the RIGHT edge —
                            // which is where the identity block belongs, away
                            // from the fox artwork on the left.
                            crossAxisAlignment: CrossAxisAlignment.start,
                            // Centred so the block sits in the card's optical
                            // middle instead of hugging the top and leaving a
                            // dead band underneath.
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              // NAME + flag
                              FutureBuilder<Result<User>>(
                                future: profileFuture,
                                builder: (context, snapshot) {
                                  final profile =
                                      snapshot.data?.isSuccess == true ? snapshot.data!.data : null;
                                  final flag = countryFlagEmoji(profile?.countryCode);
                                  return Row(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.start,
                                    children: [
                                      if (flag != null) ...[
                                        Text(flag, style: const TextStyle(fontSize: 20)),
                                        const SizedBox(width: 6),
                                      ],
                                      Consumer(builder: (context, ref, _) {
                                        final live = ref.watch(roomControllerProvider(widget.roomId));
                                        final owner = seat.userId == live.ownerId;
                                        if (!owner && !live.adminIds.contains(seat.userId)) return const SizedBox.shrink();
                                        return Padding(padding: const EdgeInsets.symmetric(horizontal: 4),
                                          child: RoomRoleChip(isOwner: owner, size: 20));
                                      }),
                                      Flexible(
                                        child: Text(
                                          seat.username ?? 'Unknown',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          textAlign: TextAlign.right,
                                          style: const TextStyle(
                                            fontSize: 20,
                                            fontWeight: FontWeight.w800,
                                            color: Colors.white,
                                            shadows: [
                                              Shadow(color: Colors.black87, blurRadius: 6, offset: Offset(0, 2)),
                                            ],
                                          ),
                                        ),
                                      ),
                                      // العمر + علامة الجنس بجانب الاسم مباشرة.
                                      if (profile?.age != null ||
                                          profile?.gender == 'male' ||
                                          profile?.gender == 'female') ...[
                                        const SizedBox(width: 8),
                                        _ageGenderChip(profile),
                                      ],
                                    ],
                                  );
                                },
                              ),
                              const SizedBox(height: 8),

                              // IDENTITY ROWS. Layout the client asked for:
                              //   فهد ♂ 40           ← name row, above
                              //   وكيل / مضيف        ← directly under the name
                              //   VIP 14  LV 22   ID 100029   ← ID pushed to
                              //                                 the LEFT end of
                              //                                 the level row
                              //   [شارات المستخدم]   ← the row the ID vacated
                              //
                              // Level/VIP/ID render instantly from live seat
                              // data; agency/family/badges fill in when the
                              // profile fetch resolves. Nothing is ever a
                              // placeholder: each chip is omitted until real.
                              FutureBuilder<Result<User>>(
                                future: profileFuture,
                                builder: (context, snapshot) {
                                  final profile =
                                      snapshot.data?.isSuccess == true ? snapshot.data!.data : null;
                                  final medals = profile?.achievements ?? const <AchievementBadge>[];

                                  return Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      // ── وكيل / مضيف, right under the name ──
                                      if (profile?.agencyRole != null) ...[
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            _badgePill(
                                              profile!.agencyRole == 'agent' ? tr('وكيل', "Agent") : tr('مضيف', "Host"),
                                              profile.agencyRole == 'agent'
                                                  ? const Color(0xFFF59E0B)
                                                  : const Color(0xFF14B8A6),
                                              Icons.workspace_premium,
                                            ),
                                            if (profile.agencyName != null &&
                                                profile.agencyName!.isNotEmpty) ...[
                                              const SizedBox(width: 6),
                                              Flexible(
                                                child: Text(
                                                  profile.agencyName!,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w600,
                                                    shadows: [
                                                      Shadow(color: Colors.black87, blurRadius: 4),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                      ],

                                      // ── VIP · LV ……… ID (ID on the left) ──
                                      Row(
                                        children: [
                                          if (seat.vipLevel > 0) ...[
                                            VipBadge(level: seat.vipLevel),
                                            const SizedBox(width: 6),
                                          ],
                                          _badgePill(
                                              'LV ${seat.level}', const Color(0xFF10B981), Icons.terrain),
                                          const Spacer(),
                                          _badgePill(
                                            'ID ${seat.displayId ?? seat.userId ?? ''}',
                                            const Color(0xFFF59E0B),
                                            Icons.badge_outlined,
                                          ),
                                        ],
                                      ),

                                      // ── شارات المستخدم, in the row the ID
                                      // used to occupy. Family and the perfect-
                                      // mic mark ride along here.
                                      if (medals.isNotEmpty ||
                                          (profile?.familyName?.isNotEmpty ?? false)) ...[
                                        const SizedBox(height: 6),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 4,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          children: [
                                            for (final m in medals)
                                              Tooltip(
                                                message: m.name,
                                                child: UserBadgeImage(m.iconUrl),
                                              ),
                                            if (profile?.familyName != null &&
                                                profile!.familyName!.isNotEmpty)
                                              _badgePill(profile.familyName!, const Color(0xFF8B5CF6),
                                                  Icons.shield),
                                            MicPerfectBadge(userId: seat.userId),
                                          ],
                                        ),
                                      ] else ...[
                                        const SizedBox(height: 6),
                                        MicPerfectBadge(userId: seat.userId),
                                      ],
                                    ],
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      ),

                      // CROWN — the gold ornament from the supplied nameplate
                      // art, sitting across the banner's top edge.
                      //
                      // The asset is a full nameplate: gold crown on top of a
                      // large opaque purple plaque. Showing only the crown is
                      // purely an alignment problem — BoxFit.fitWidth scales
                      // the image to the card width, which makes it far taller
                      // than this 46px box, and the DEFAULT centre alignment
                      // then crops to the middle band (the plaque). Anchoring
                      // to topCenter keeps the crop on the gold instead.
                      Positioned(
                        top: -20,
                        left: 0,
                        right: 0,
                        child: IgnorePointer(
                          child: ClipRect(
                            child: Align(
                              alignment: Alignment.topCenter,
                              heightFactor: 1,
                              child: SizedBox(
                                height: 46,
                                child: Image.asset(
                                  _profileCardCrown,
                                  fit: BoxFit.fitWidth,
                                  alignment: Alignment.topCenter,
                                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                      // AVATAR — overlaps the banner's top-right corner.
                      Positioned(
                        top: -14,
                        right: 10,
                        child: GestureDetector(
                          onTap: isMine
                              ? null
                              : () {
                                  Navigator.pop(context);
                                  final roomState = ref.read(roomControllerProvider(widget.roomId));
                                  // Same hand-off as the PiP button: whatever
                                  // pops this route next must not kill the room
                                  // audio the bubble is still representing.
                                  _handedOffToPip = true;
                                  ref.read(pipProvider.notifier).activate(
                                        roomId: widget.roomId,
                                        roomName: ref.read(roomsProvider).findById(widget.roomId)?.name,
                                        roomImageUrl: roomState.roomImageUrl,
                                      );
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => ProfileScreen(userId: seat.userId!, roomId: widget.roomId),
                                    ),
                                  );
                                },
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 84,
                                height: 84,
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    if (seat.avatarFrameUrl != null && seat.avatarFrameUrl!.isNotEmpty)
                                      FramedAvatar(
                                        size: 84,
                                        avatarSize: 52,
                                        frame: AvatarFrame.fromUrl(seat.avatarFrameUrl!),
                                        imageUrl: seat.avatarUrl,
                                        fallbackText: seat.username,
                                        glow: false,
                                      )
                                    else
                                      Container(
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          border: Border.all(color: Colors.white, width: 2.5),
                                        ),
                                        child: CircleAvatar(
                                          radius: 30,
                                          backgroundImage:
                                              seat.avatarUrl != null ? appImage(seat.avatarUrl!, 60) : null,
                                          child: seat.avatarUrl == null
                                              ? const Icon(Icons.person, color: Colors.white, size: 30)
                                              : null,
                                        ),
                                      ),
                                    Positioned(
                                      right: 6,
                                      bottom: 6,
                                      child: OnlineDot(userId: seat.userId, size: 16),
                                    ),
                                  ],
                                ),
                              ),

                              // (وكيل/مضيف lives in the badge row with the agency
                              // name under it — not here.)
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // ── MEDALS BAR (الميداليات) ──
                  // The badges now sit in the identity block, in the row the ID
                  // moved out of, so this rail only appears when there are MORE
                  // than fit up there — otherwise it repeats what is already on
                  // screen. Hidden entirely when nothing is unlocked.
                  FutureBuilder<Result<User>>(
                    future: profileFuture,
                    builder: (context, snapshot) {
                      final profile = snapshot.data?.isSuccess == true ? snapshot.data!.data : null;
                      final medals = profile?.achievements ?? const <AchievementBadge>[];
                      if (medals.length <= 3) return const SizedBox.shrink();

                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.28),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: Colors.white.withOpacity(0.10)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.arrow_back_ios, size: 13, color: Colors.white38),
                            const SizedBox(width: 6),
                            Expanded(
                              child: SizedBox(
                                height: BadgeSize.value + 8,
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  reverse: true,
                                  itemCount: medals.length,
                                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                                  itemBuilder: (_, i) {
                                    final m = medals[i];
                                    return Tooltip(
                                      message: m.name,
                                      child: UserBadgeImage(m.iconUrl),
                                    );
                                  },
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(tr('الميداليات', "Medals"),
                                style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700)),
                          ],
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 12),

                  // ── العلاقة — the couple card, compact ──
                  // Same card as the profile page. Gender comes from the
                  // profile fetch above (blue/pink ring); until it resolves the
                  // card still draws with the default sides, and it draws
                  // nothing at all when this user has no CP. Tapping opens the
                  // full profile, which is where the pair can be managed.
                  FutureBuilder<Result<User>>(
                    future: profileFuture,
                    builder: (context, snapshot) {
                      final profile = snapshot.data?.isSuccess == true ? snapshot.data!.data : null;
                      return CpCoupleSection(
                        userId: seat.userId!,
                        isOwnProfile: isMine,
                        ownerName: profile?.name ?? seat.username ?? '',
                        ownerAvatarUrl: profile?.avatarUrl ?? seat.avatarUrl,
                        ownerDisplayId: profile?.displayId ?? seat.displayId,
                        ownerGender: profile?.gender,
                        compact: true,
                        showTitle: false,
                        onTap: () {
                          Navigator.pop(context);
                          // Same hand-off as tapping the avatar above: the
                          // room keeps playing in the PiP bubble.
                          final roomState = ref.read(roomControllerProvider(widget.roomId));
                          _handedOffToPip = true;
                          ref.read(pipProvider.notifier).activate(
                                roomId: widget.roomId,
                                roomName: ref.read(roomsProvider).findById(widget.roomId)?.name,
                                roomImageUrl: roomState.roomImageUrl,
                              );
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => ProfileScreen(userId: seat.userId!, roomId: widget.roomId),
                            ),
                          );
                        },
                      );
                    },
                  ),
                  const SizedBox(height: 12),

                  // ACTIONS — role-based
                  if (isMine) ...[
                    // Own seat: leave button
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.redAccent,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        icon: const Icon(Icons.logout, color: Colors.white),
                        label: Text(tr('مغادرة المقعد', "Leave seat"), style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
                        onPressed: () {
                          Navigator.pop(context);
                          _emitLeaveSeat(seatNumber);
                        },
                      ),
                    ),
                  ] else ...[
                    // Other user: 4 equal circular buttons. Listed gift-first
                    // because the app is RTL — the first child lands on the
                    // RIGHT, which puts إرسال هدية rightmost and @ leftmost,
                    // matching the reference.
                    Row(children: [
                      Expanded(
                        child: _circleActionBtn(Icons.card_giftcard, tr('إرسال هدية', "Send gift"), const Color(0xFFDB2777), () {
                          Navigator.pop(context);
                          _openGiftSheetToUser(context, _Recipient(
                              id: seat.userId!, name: seat.username ?? '', avatarUrl: seat.avatarUrl));
                        }),
                      ),
                      Expanded(
                        child: _circleActionBtn(Icons.chat_bubble_rounded, tr('الدردشة', "Chat"), const Color(0xFFF472B6), () {
                          Navigator.pop(context);
                          _openDirectChat(_Recipient(id: seat.userId!, name: seat.username ?? '', avatarUrl: seat.avatarUrl));
                        }),
                      ),
                      Expanded(
                        child: _circleActionBtn(Icons.favorite, tr('متابعة', "Continue"), const Color(0xFF22D3EE), () {
                          Navigator.pop(context);
                          unawaited(_handleFollowFromRoom(seat.userId!));
                        }),
                      ),
                      Expanded(
                        child: _circleActionBtn(Icons.alternate_email_rounded, '@', const Color(0xFF4ADE80), () {
                          Navigator.pop(context);
                          setState(() => _showChatPanel = true);
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            _topChatFocus.requestFocus();
                            final mention = '@${seat.username ?? 'user'} ';
                            _externalTextController.text = mention;
                            _externalTextController.selection = TextSelection.fromPosition(
                                TextPosition(offset: _externalTextController.text.length));
                          });
                        }),
                      ),
                    ]),
                    Consumer(builder: (context, ref, _) {
                      final live = ref.watch(roomControllerProvider(widget.roomId));
                      final me = ref.watch(authStateProvider).user?.id;
                      final canManage = me == live.ownerId || live.adminIds.contains(me);
                      if (!canManage || seat.userId == null || seat.userId == me) return const SizedBox.shrink();
                      final blocked = live.chatBlockedUserIds.contains(seat.userId);
                      return TextButton.icon(
                        icon: Icon(blocked ? Icons.chat : Icons.comments_disabled),
                        label: Text(blocked ? tr('فك حظر الكتابة', 'Unblock chat') : tr('حظر الكتابة', 'Block chat')),
                        onPressed: () => SocketService().emit('room_chat_block', {
                          'roomId': widget.roomId, 'userId': seat.userId, 'blocked': !blocked,
                        }),
                      );
                    }),
                    // ── Moderation ──
                    // Two different powers live here and used to be gated as
                    // one, which is why a PLATFORM admin who happened not to
                    // own the room saw nothing at all
                    // ("الادمن ليس له اي صلاحيات"):
                    //   • room controls (mute/kick/lock/…) — room owner or
                    //     room supervisor;
                    //   • حظر من التطبيق — platform admin, in ANY room.
                    // Neither is ever offered against platform staff:
                    // "ولا احد ياخد اجراء ضده".
                    if ((isAdmin || _iAmPlatformAdmin) && !_isPlatformStaff(seat)) ...[
                      const SizedBox(height: 14),
                      Divider(color: Colors.white.withOpacity(0.12)),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          // A18 — كتم / فك كتم for a PLATFORM admin too, in any
                          // room including a super admin's. Kicking, blocking
                          // and appointing stay room-only: the client listed a
                          // platform admin's powers as the ban durations plus
                          // the four mic controls, nothing more.
                          if (isAdmin || _iAmPlatformAdmin)
                            _adminChipBtn(seat.forceMuted ? Icons.mic : Icons.mic_off,
                                seat.forceMuted ? tr('فك كتم المايك', "Unmute mic") : tr('منع من المايك', "Ban from mic"),
                                Colors.orange, () async {
                              Navigator.pop(context);
                              await _forceMute(seat.userId, !seat.forceMuted);
                            }),
                          if (isAdmin) ...
                          [
                          // Seat-bound actions only make sense for a real seat.
                          // The card also opens for a chat writer who is not on
                          // one (seatNumber -1), where these would act on a
                          // seat that doesn't exist.
                          if (seatNumber > 0)
                            _adminChipBtn(Icons.remove_circle_outline, tr('إزالة من المايك', "Remove from mic"), Colors.red, () {
                              Navigator.pop(context);
                              ref.read(roomControllerProvider(widget.roomId).notifier)
                                  .removeSeat(seatNumber: seatNumber, targetUserId: seat.userId!);
                              SocketService().emit('remove_from_seat', {
                                'roomId': widget.roomId,
                                'seatNumber': seatNumber,
                                'targetUserId': seat.userId,
                              });
                              _showRoomSnack(tr('تم إزالة المستخدم من الميكروفون', "User removed from mic"));
                            }),
                          _adminChipBtn(Icons.block, tr('منع من المقعد', "Ban from seat"), Colors.deepOrange, () async {
                            Navigator.pop(context);
                            await _setSeatBlock(seat.userId, true);
                          }),
                          _adminChipBtn(Icons.exit_to_app, tr('طرد من الغرفة', "Kick from room"), Colors.redAccent, () async {
                            Navigator.pop(context);
                            await _promptKickUser(seat.userId);
                          }),
                          _adminChipBtn(Icons.shield_moon_outlined, tr('تعيين مشرف', "Appoint moderator"), Colors.cyan, () async {
                            Navigator.pop(context);
                            await _appointSupervisor(seat.userId);
                          }),
                          ],
                          // A18 — قفل / فك قفل المقعد, likewise open to a
                          // platform admin.
                          if ((isAdmin || _iAmPlatformAdmin) && seatNumber > 0)
                            Builder(builder: (ctx) {
                              final isSeatLocked = ref.read(roomControllerProvider(widget.roomId))
                                  .lockedSeats.contains(seatNumber);
                              return _adminChipBtn(
                                isSeatLocked ? Icons.lock_open : Icons.lock_outline,
                                isSeatLocked ? tr('فك قفل المقعد', "Unlock seat") : tr('قفل المقعد', "Lock seat"),
                                isSeatLocked ? Colors.lightGreen : Colors.amber,
                                () {
                                  Navigator.pop(context);
                                  final newLocked = !isSeatLocked;
                                  ref.read(roomControllerProvider(widget.roomId).notifier)
                                      .toggleSeatLock(seatNumber: seatNumber, locked: newLocked);
                                  _showRoomSnack(newLocked ? tr('تم قفل المقعد $seatNumber', "Seat $seatNumber locked") : tr('تم فك قفل المقعد $seatNumber', "Seat $seatNumber unlocked"));
                                },
                              );
                            }),
                          // Platform ban, straight off the mic — independent of
                          // any room role. A room owner moderates HIS room; a
                          // platform admin bans from the app.
                          if (_iAmPlatformAdmin)
                            _adminChipBtn(Icons.gavel, tr('حظر من التطبيق', "Ban from app"), Colors.red.shade700, () async {
                              Navigator.pop(context);
                              await _promptBanUser(seat.userId, seat.username ?? tr('المستخدم', "User"));
                            }),
                        ],
                      ),
                    ],
                  ],
                ],
              ),
              ),
            ),
          ),
          ),
        );
      },
    );
  }

  Widget _adminChipBtn(IconData icon, String label, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: color.withOpacity(0.18),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withOpacity(0.45)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 15),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }

  // ignore: unused_element
  void _showLeaveSeatSheet(BuildContext context, int seatNumber, SeatData seat) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) {
        return Container(
          height: MediaQuery.of(context).size.height * 0.90,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF8B0050), Color(0xFF4A0080), Color(0xFF2E004F)],
            ),
            borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
          ),
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
            child: Stack(
              children: [
                // ── rose petal background decoration ──
                Positioned.fill(
                  child: CustomPaint(painter: RosePetalPainter()),
                ),

                // ── couple photo at top ──
                Positioned(
                  top: 0, left: 0, right: 0,
                  height: 280,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // gradient background instead of image
                      Container(
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0xFFFF85A1), Color(0xFFFF4081), Color(0xFF8B0050)],
                          ),
                        ),
                      ),
                      // fade to bg at bottom
                      Positioned(
                        bottom: 0, left: 0, right: 0,
                        height: 100,
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.transparent, const Color(0xFF4A0080).withOpacity(0.95)],
                            ),
                          ),
                        ),
                      ),
                      // title text
                      Positioned(
                        top: 40,
                        left: 0, right: 0,
                        child: Text(
                          tr('إرتباط', "Relationship"),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 30,
                            fontWeight: FontWeight.w900,
                            color: Colors.white,
                            fontFamily: 'Georgia',
                            shadows: [
                              Shadow(color: Color(0xFFFF4081), blurRadius: 20),
                              Shadow(color: Colors.black54, blurRadius: 8, offset: Offset(0, 2)),
                            ],
                          ),
                        ),
                      ),
                      // "قواعد" button
                      Positioned(
                        top: 40, right: 16,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFF4081).withOpacity(0.85),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: Colors.white30),
                          ),
                          child: Text(tr('قواعد', "Rules"), style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ],
                  ),
                ),

                // ── main scrollable content ──
                SafeArea(
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        const SizedBox(height: 12),
                        // handle
                        Container(width: 40, height: 4,
                            decoration: BoxDecoration(color: Colors.white30, borderRadius: BorderRadius.circular(2))),

                        // space for the top image
                        const SizedBox(height: 200),

                        // ── floral heart frame with two avatars ──
                        SizedBox(
                          height: 180,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              // outer glow ring
                              Container(
                                width: 260, height: 160,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(80),
                                  gradient: RadialGradient(colors: [
                                    Colors.pinkAccent.withOpacity(0.3),
                                    Colors.transparent,
                                  ]),
                                  border: Border.all(color: Colors.pinkAccent.withOpacity(0.4), width: 2),
                                  boxShadow: [
                                    BoxShadow(color: Colors.pinkAccent.withOpacity(0.3), blurRadius: 20, spreadRadius: 4),
                                  ],
                                ),
                              ),
                              // avatars row
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  // left avatar (partner)
                                  _framedCpAvatar(seat.relationPartner?.avatarUrl, 50, isLeft: true),
                                  const SizedBox(width: 16),
                                  // heart icon center
                                  Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.favorite, color: Colors.red, size: 32),
                                      const SizedBox(height: 4),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: Colors.pinkAccent.withOpacity(0.3),
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: const Text('❤️', style: TextStyle(fontSize: 14)),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(width: 16),
                                  // right avatar (seat user)
                                  _framedCpAvatar(seat.avatarUrl, 50, isLeft: false),
                                ],
                              ),
                            ],
                          ),
                        ),

                        // ── couple names ──
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Text(
                            '❤️ ${seat.username ?? ''} & ${seat.relationPartner?.name ?? '...'} ❤️',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              shadows: [Shadow(color: Colors.pinkAccent, blurRadius: 8)],
                            ),
                          ),
                        ),

                        const SizedBox(height: 24),

                        // ── skill points cards ──
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Row(
                            children: [
                              Expanded(child: _cpSkillCard(tr('تصنيف نقاط المهارة', "Skill point ranking"), '0', const Color(0xFFFF69B4))),
                              const SizedBox(width: 12),
                              Expanded(child: _cpSkillCard(tr('مكافأة نقاط المهارة', "Skill point reward"), '0', const Color(0xFFBA55D3))),
                            ],
                          ),
                        ),

                        const SizedBox(height: 24),

                        // ── weekly ranking section ──
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Container(
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(
                                colors: [Color(0xFF6A0080), Color(0xFF4A0060)],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(color: Colors.pinkAccent.withOpacity(0.4)),
                              boxShadow: [BoxShadow(color: Colors.pinkAccent.withOpacity(0.2), blurRadius: 12)],
                            ),
                            child: Column(
                              children: [
                                // header
                                Container(
                                  padding: const EdgeInsets.symmetric(vertical: 10),
                                  width: double.infinity,
                                  decoration: const BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [Color(0xFFFF4081), Color(0xFFAD1457)],
                                    ),
                                    borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                                  ),
                                  child: Text(
                                    tr('ترتيب هذا الأسبوع', "This week's ranking"),
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    children: [
                                      // countdown
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: Colors.pinkAccent.withOpacity(0.15),
                                          borderRadius: BorderRadius.circular(20),
                                          border: Border.all(color: Colors.pinkAccent.withOpacity(0.3)),
                                        ),
                                        child: const Text(
                                          '01Days 01:04:30',
                                          style: TextStyle(color: Colors.white70, fontSize: 13),
                                        ),
                                      ),
                                      const SizedBox(height: 16),
                                      // rank row
                                      Container(
                                        padding: const EdgeInsets.all(12),
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            colors: [Colors.pinkAccent.withOpacity(0.2), Colors.purpleAccent.withOpacity(0.1)],
                                          ),
                                          borderRadius: BorderRadius.circular(16),
                                          border: Border.all(color: Colors.pinkAccent.withOpacity(0.3)),
                                        ),
                                        child: Row(
                                          children: [
                                            // rank number
                                            Container(
                                              width: 32, height: 32,
                                              decoration: const BoxDecoration(
                                                shape: BoxShape.circle,
                                                gradient: LinearGradient(colors: [Color(0xFFFF4081), Color(0xFFFF80AB)]),
                                              ),
                                              child: const Center(
                                                child: Text('1', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                                              ),
                                            ),
                                            const SizedBox(width: 12),
                                            // two avatars overlapping
                                            SizedBox(
                                              width: 56, height: 36,
                                              child: Stack(
                                                children: [
                                                  CircleAvatar(
                                                    radius: 18,
                                                    backgroundImage: seat.avatarUrl != null ? appImage(seat.avatarUrl!, 36) : null,
                                                    backgroundColor: Colors.pinkAccent,
                                                  ),
                                                  Positioned(
                                                    right: 0,
                                                    child: CircleAvatar(
                                                      radius: 18,
                                                      backgroundImage: seat.relationPartner?.avatarUrl != null
                                                          ? appImage(seat.relationPartner!.avatarUrl!, 36)
                                                          : null,
                                                      backgroundColor: Colors.purpleAccent,
                                                      child: const Icon(Icons.favorite, size: 14, color: Colors.white),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    seat.username ?? '',
                                                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                  ),
                                                  if (seat.relationPartner?.name != null)
                                                    Text(
                                                      seat.relationPartner!.name,
                                                      style: const TextStyle(color: Colors.white60, fontSize: 11),
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                    ),
                                                ],
                                              ),
                                            ),
                                            // Full coin count — abbreviations (K/M)
                                            // are only allowed under the mic.
                                            Text(
                                              '${ref.read(roomControllerProvider(widget.roomId)).seatEarnings24h[seat.userId] ?? 0}',
                                              style: const TextStyle(color: Color(0xFFFF80AB), fontSize: 15, fontWeight: FontWeight.bold),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),

                        const SizedBox(height: 24),

                        // ── leave seat button ──
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: GestureDetector(
                            onTap: () {
                              Navigator.pop(context);
                              _emitLeaveSeat(seatNumber);
                            },
                            child: Container(
                              width: double.infinity,
                              height: 52,
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(colors: [Color(0xFFFF4081), Color(0xFFAD1457)]),
                                borderRadius: BorderRadius.circular(30),
                                boxShadow: [BoxShadow(color: Colors.pinkAccent.withOpacity(0.4), blurRadius: 12)],
                              ),
                              child: Center(
                                child: Text(tr('مغادرة المقعد', "Leave seat"), style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                              ),
                            ),
                          ),
                        ),

                        const SizedBox(height: 40),
                      ],
                    ),
                  ),
                ),

                // ── close button ──
                Positioned(
                  top: 15, right: 15,
                  child: SafeArea(
                    child: GestureDetector(
                      onTap: () => Navigator.pop(context),
                      child: Container(
                        width: 32, height: 32,
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.4),
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white24),
                        ),
                        child: const Icon(Icons.close, color: Colors.white70, size: 18),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _emitLeaveSeat(int seatNumber) {
    ref.read(roomControllerProvider(widget.roomId).notifier).leaveSeat(seatNumber: seatNumber);
  }

  Widget _framedCpAvatar(String? url, double radius, {required bool isLeft}) {
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: const LinearGradient(colors: [Color(0xFFFF4081), Color(0xFFFF80AB)]),
        boxShadow: [BoxShadow(color: Colors.pinkAccent.withOpacity(0.6), blurRadius: 14, spreadRadius: 2)],
      ),
      padding: const EdgeInsets.all(3),
      child: CircleAvatar(
        radius: radius,
        backgroundImage: url != null ? appImage(url, radius * 2) : null,
        backgroundColor: Colors.grey[800],
        child: url == null ? const Icon(Icons.person, color: Colors.white) : null,
      ),
    );
  }

  Widget _adminSeatOption({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(width: 16),
            Text(
              label,
              style: TextStyle(
                color: color == Colors.white54 ? Colors.white54 : Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cpSkillCard(String title, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [color.withOpacity(0.8), color.withOpacity(0.4)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.6), width: 1.5),
        boxShadow: [BoxShadow(color: color.withOpacity(0.3), blurRadius: 10)],
      ),
      child: Column(
        children: [
          Text(title, textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text(value, style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  /// العمر وعلامة الجنس — تعرض بجانب الاسم في كرت البروفايل داخل الغرفة.
  /// كانت علامة الجنس ملتصقة بالليفل، والصح أن تكون مع العمر.
  Widget _ageGenderChip(User? profile) {
    final isFemale = profile?.gender == 'female';
    final hasGender = profile?.gender == 'male' || isFemale;
    final color = hasGender
        ? (isFemale ? const Color(0xFFEC4899) : const Color(0xFF3B82F6))
        : const Color(0xFF3B82F6);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.9),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasGender)
            Icon(isFemale ? Icons.female : Icons.male, color: Colors.white, size: 14),
          if (hasGender && profile?.age != null) const SizedBox(width: 3),
          if (profile?.age != null)
            Text(
              '${profile!.age}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
        ],
      ),
    );
  }

  Widget _badgePill(String label, Color color, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.18),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.45)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  Widget roomStatCard(String num, String label, Color c1, Color c2, Color accent, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: [c1, c2], begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: accent.withOpacity(0.3)),
      ),
      child: Column(children: [
        Container(
          width: 36, height: 36,
          decoration: BoxDecoration(shape: BoxShape.circle, color: accent.withOpacity(0.2)),
          child: Icon(icon, color: accent, size: 18),
        ),
        const SizedBox(height: 6),
        Text(num, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700, color: accent, height: 1)),
        const SizedBox(height: 4),
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.white70), textAlign: TextAlign.center),
      ]),
    );
  }

  Widget _actionBtn(IconData icon, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 50, height: 50,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withOpacity(0.09),
          border: Border.all(color: color.withOpacity(0.5)),
        ),
        child: Icon(icon, color: color, size: 20),
      ),
    );
  }

  /// Circular icon button with a label underneath — the profile card's
  /// action row (@ / متابعة / الدردشة / إرسال هدية).
  Widget _circleActionBtn(IconData icon, String label, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color.withOpacity(0.18),
              border: Border.all(color: color.withOpacity(0.5)),
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(height: 4),
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11)),
        ],
      ),
    );
  }


  Future<void> _applyRoomImage({required _RoomImageType type, required String url}) async {
    await _roomReady.future;

    final notifier = ref.read(roomControllerProvider(widget.roomId).notifier);

    if (type == _RoomImageType.roomImage) {
      notifier.setRoomImageUrlLocal(url);
      await _updateRoomImageInBackend(url, isCover: true);
    } else {
      notifier.setRoomBackgroundUrlLocal(url);
      // Persist + broadcast to everyone in the room (room_background_changed).
      try {
        await _api.updateRoomBackground({
          'roomId': widget.roomId,
          'room_id': widget.roomId,
          'backgroundImageUrl': url,
        });
      } catch (e) {
        _showRoomSnack(tr('تعذر حفظ الخلفية: $e', "Could not save background: $e"), error: true);
      }
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(type == _RoomImageType.roomImage
              ? 'Room image updated'
              : 'Background updated'),
        ),
      );
    }
  }
  void _openAdminSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) {
        return DraggableScrollableSheet(
          initialChildSize: 0.55,
          minChildSize: 0.35,
          maxChildSize: 0.92,
          builder: (context, scrollCtrl) {
            return Container(
              decoration: const BoxDecoration(
                color: Color(0xFF0F0F12),
                borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
              ),
              child: ListView(
                controller: scrollCtrl,
                padding: EdgeInsets.fromLTRB(
                  16, 12, 16,
                  18 + MediaQuery.of(context).viewInsets.bottom,
                ),
                children: [
                  Center(
                    child: Container(
                      width: 46, height: 5,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    tr('إدارة الغرفة', "Room management"),
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: AdminActionCard(
                          title: tr('صورة الغرفة', "Room image"),
                          subtitle: tr('رفع صورة من الهاتف', "Upload an image from your phone"),
                          icon: Icons.image,
                          onTap: () => _pickUploadAndSaveRoomImage(isBackground: false),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: AdminActionCard(
                          title: tr('خلفية الغرفة', "Room background"),
                          subtitle: tr('رفع خلفية من الهاتف', "Upload a background from your phone"),
                          icon: Icons.wallpaper,
                          onTap: () => _pickUploadAndSaveRoomImage(isBackground: true),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  // --- HELPER METHODS (Add these to your _RoomScreenState class) ---

  Widget _cpAvatar(String? url, double radius) {
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: Colors.pinkAccent, width: 2),
        boxShadow: [BoxShadow(color: Colors.pinkAccent.withOpacity(0.5), blurRadius: 10)],
      ),
      child: CircleAvatar(
        radius: radius,
        backgroundImage: url != null ? appImage(url, radius * 2) : null,
        backgroundColor: Colors.grey[800],
        child: url == null ? const Icon(Icons.person, color: Colors.white) : null,
      ),
    );
  }

/*  Widget _cpMiniAvatar(String? url1, String? url2) {
    return SizedBox(
      width: 50, height: 35,
      child: Stack(
        children: [
          CircleAvatar(radius: 15, backgroundImage: url1 != null ? NetworkImage(url1) : null),
          Positioned(
            right: 0,
            child: CircleAvatar(radius: 15, backgroundImage: url2 != null ? NetworkImage(url2) : null),
          ),
        ],
      ),
    );
  }*/

  Widget _skillCard(String title, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 15),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.5), width: 1.5),
      ),
      child: Column(
        children: [
          Text(title, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.bold)),
          const SizedBox(height: 5),
          Text(value, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }





  /// SPEC52 #16 — ONE recipient list for every gift entry point, built from
  /// the room's SEATS (not only who is online):
  ///   1. the pre-selected person (if any),
  ///   2. every occupied mic in seat order — me included, WITH my seat number
  ///      (self used to be added first without it, so "المايكات" skipped me),
  ///   3. the room owner even when he is not here, as the owner's seat
  ///      (seatNumber 0). He is a real account, so a gift to him lands in his
  ///      own balance like any other,
  ///   4. everyone else online.
  /// «الجميع على المايك» therefore = all occupied mics + the absent owner.
  List<GiftRecipient> _giftRecipients({int? firstId, String? firstName, String? firstAvatar}) {
    final me = ref.read(authStateProvider).user;
    final state = ref.read(roomControllerProvider(widget.roomId));
    final room = ref.read(roomsProvider).findById(widget.roomId);
    final ids = <int>{};
    final list = <GiftRecipient>[];
    final seatOf = <int, int>{
      for (final s in state.seats.values)
        if (s.userId != null) s.userId!: s.seatNumber,
    };
    void add(int id, String name, String? avatarUrl, {int? seatNumber}) {
      if (id <= 0 || !ids.add(id)) return;
      list.add(GiftRecipient(id: id, name: name, avatarUrl: avatarUrl, seatNumber: seatNumber ?? seatOf[id]));
    }

    if (firstId != null) add(firstId, firstName ?? 'User #$firstId', firstAvatar);
    final seated = state.seats.values.where((s) => s.userId != null).toList()
      ..sort((a, b) => a.seatNumber.compareTo(b.seatNumber));
    for (final s in seated) {
      add(s.userId!, s.username ?? 'User #${s.userId}', s.avatarUrl, seatNumber: s.seatNumber);
    }
    final ownerId = state.ownerId != 0 ? state.ownerId : (room?.ownerId ?? room?.owner?.id ?? 0);
    if (ownerId > 0 && !seatOf.containsKey(ownerId)) {
      add(ownerId, room?.owner?.name ?? tr('صاحب الغرفة', "Room owner"), room?.owner?.avatarUrl, seatNumber: 0);
    }
    if (me != null) add(me.id, me.name ?? tr('أنا', "Me"), me.avatarUrl);
    for (final u in state.onlineUsers.values) {
      add(u.id, u.name ?? 'User #${u.id}', u.avatarUrl);
    }
    return list;
  }

  /// Open the gift sheet for sending gifts
  void _openGiftSheet(BuildContext context) {
    final auth = ref.read(authStateProvider);
    final myId = auth.user?.id;

    if (myId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('سجّل الدخول أولاً', 'Login first'))),
      );
      return;
    }

    final recipients = _giftRecipients();

    _showRoomGiftPicker(
      context,
      repository: _giftRepository,
      recipients: recipients,
      roomId: widget.roomId,
      balance: auth.user?.coinsBalance ?? auth.user?.coins ?? 0,
      onBalanceChanged: (_) {},
    );
  }
}

// Preserve the picker's normal request/error handling while handing successful
// sends to the room, whose combo control outlives the modal route.
class _RoomGiftRepository extends GiftRepository {
  _RoomGiftRepository(this.onSent);
  final void Function(Future<void> Function()) onSent;

  @override
  Future<GiftSendResult> send({required String giftId, required int recipientId,
    int? roomId, int quantity = 1, String? comboKey}) async {
    final result = await super.send(giftId: giftId, recipientId: recipientId,
      roomId: roomId, quantity: quantity, comboKey: comboKey);
    onSent(() async {
      await send(giftId: giftId, recipientId: recipientId, roomId: roomId,
        quantity: quantity, comboKey: comboKey);
    });
    return result;
  }

  @override
  Future<GiftBatchSendResult> sendBatch({required String giftId,
    required List<int> recipientIds, int? roomId, int quantity = 1,
    String? comboKey}) async {
    final recipients = List<int>.of(recipientIds);
    final result = await super.sendBatch(giftId: giftId, recipientIds: recipients,
      roomId: roomId, quantity: quantity, comboKey: comboKey);
    if (result.sent > 0) onSent(() async {
      await sendBatch(giftId: giftId, recipientIds: recipients, roomId: roomId,
        quantity: quantity, comboKey: comboKey);
    });
    return result;
  }
}

/// Reports the laid-out header height without rebuilding its live bar widgets.
class _RoomTopBarsMeasure extends SingleChildRenderObjectWidget {
  const _RoomTopBarsMeasure({required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  _RoomTopBarsRenderBox createRenderObject(BuildContext context) =>
      _RoomTopBarsRenderBox(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RoomTopBarsRenderBox renderObject) {
    renderObject.onHeight = onHeight;
  }
}

class _RoomTopBarsRenderBox extends RenderProxyBox {
  _RoomTopBarsRenderBox(this.onHeight);
  ValueChanged<double> onHeight;
  double? _lastHeight;

  @override
  void performLayout() {
    super.performLayout();
    if (_lastHeight == size.height) return;
    _lastHeight = size.height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) onHeight(size.height);
    });
  }
}

class _Recipient {
  final int id;
  final String name;
  final String? avatarUrl;
  _Recipient({required this.id, required this.name, this.avatarUrl});
}
