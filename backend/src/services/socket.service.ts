import { MIN_ROOM_SEATS, MAX_ROOM_SEATS } from '../utils/roomSeats';
import { seatsAboveMax, moveRejection, shouldReconcileMute } from './seatRules';
import { LeasedSeats, SeatLease, SEAT_LEASE_MS, SEAT_STALE_MS, seatHolders, livenessAction } from './seatLease';
import { roomEmojiOutcome } from './roomEmojiOutcome';
import { customEmojiForSend } from '../emoji/emoji.service';
import { sessionFor, joinRoomSession, sessionHeartbeat, sessionDisconnected, sessionSeat, endRoomSession, reconcileRoomSessions, LeaveReason } from './roomSession.service';
import { cairoDay } from './halalGames.service';
import { nameColorSync, vipStyleSync } from './vipStyle.service';
import { Server, Socket } from 'socket.io';
import { setGameBroadcastEmitter } from './gameBroadcast.service';
import { verifyAccessToken } from '../utils/jwt';
import prisma from '../utils/prisma';
import { shareInviter } from './roomShare.service';
import { readSettings, voiceEngineForRoom } from '../controllers/settings.controller';
import { getBanState } from '../utils/banGuard';
import { startBroadcast, endBroadcast } from './broadcast.service';
import { applySnapshot, buildSnapshot, takeSnapshotFile, writeSnapshotFile } from './roomStateSnapshot';
import { isBlockedBetween } from '../utils/blockGuard';
import { checkDmAccess } from './dmAccess.service';
import { createNotification } from './notification.service';
import { hasFeature, isFeatureOn } from './features.service';
import { cpSeatLinks } from './cpEffect.service';
import { createPublishGuard, liveKitRoomApiFromEnv } from './livekitPublishGuard';
import { DICE_TABLE_ROOM, getCurrentRoundPublic } from './skillDice.service';
import { WHEEL_TABLE_ROOM, getCurrentWheelRoundPublic } from './skillWheel.service';
import { CRAZY_ROOM, getPublicState as getCrazyWheelState } from './crazyWheel.service';
import { GREEDY_ROOM, getPublicState as getGreedyCatState } from './greedyCat.service';
import { ROULETTE_ROOM, getPublicState as getRouletteState } from './roulette.service';
import { CAR_WHEEL_ROOM, getPublicState as getCarWheelState } from './carWheel.service';
import { CRASH_ROOM, getCrashStatePublic, getCrashChat } from './crash.service';
import {
  BOXING_RING_ROOM,
  getCurrentRoundPublic as getCurrentBoxingRoundPublic,
} from './boxing.service';
// Gift sending is handled via the REST endpoint POST /api/v1/gifts/send
// which emits 'gift_sent' / 'gift_legendary_incoming' / 'gift_broadcast'
// socket events directly. The legacy 'send_gift' socket handler was
// removed when the gift system was unified.


interface AuthenticatedSocket extends Socket {
  userId?: number;
}

const roomSeats = new Map<number, Map<number, number>>();
const roomLeases = new Map<number, Map<number, SeatLease>>();
let sessionStartup: Promise<void> = Promise.resolve();
/** Copy the live beneficiary snapshot; callers cannot mutate voice seats. */
export function giftSeatSnapshot(roomId: number): Array<{ recipientId: number; seatNumber: number }> {
  return [...(roomSeats.get(roomId)?.entries() ?? [])]
    .sort(([a], [b]) => a - b)
    .map(([seatNumber, recipientId]) => ({ recipientId, seatNumber }));
}


// SPEC52 #20 — the room emoji catalogue (must match the app's) + rate limit.
const ROOM_EMOJI_IDS = new Set([
  'kiss_right', 'kiss_left', 'magnifier', 'yawn_sleep', 'heartbroken', 'clap', 'cry', 'laugh',
  'hello_sign', 'heart', 'dance', 'bride_groom', 'hug', 'couple_kiss', 'spit_right', 'spit_left',
  'wow', 'angry', 'shock', 'fire_heart', 'lol', 'sleep', 'party', 'fire_clap', 'stars', 'crown',
  'dice', 'slot',
]);
const lastRoomEmojiAt = new Map<number, number>();
const roomMuted = new Map<number, Map<number, boolean>>();
const roomMicQueue = new Map<number, number[]>();
const roomAdmins = new Map<number, Set<number>>();
const MEGA_GIFT_THRESHOLD = Number(process.env.MEGA_GIFT_THRESHOLD ?? 5000);
// Group 12: debounce entrance announcements per room+user (reconnects shouldn't spam).
// Only a dropped connection is debounced — an explicit leave_room clears the key
// below, so leaving and walking back in always replays the entrance.
const recentRoomEntries = new Map<string, number>();
const ENTRANCE_DEBOUNCE_MS = 15_000;

/**
 * Pending mic invitations, keyed by inviteId. An admin inviting a user no longer
 * seats them outright — the invitee gets a قبول / رفض prompt and is only seated
 * if they accept before the invite expires.
 */
interface PendingSeatInvite {
  roomId: number;
  seatNumber: number;
  targetUserId: number;
  fromUserId: number;
  fromUsername: string;
  expiresAt: number;
}
const pendingSeatInvites = new Map<string, PendingSeatInvite>();
const SEAT_INVITE_TTL_MS = 60_000;

function purgeExpiredSeatInvites() {
  const now = Date.now();
  for (const [id, inv] of pendingSeatInvites.entries()) {
    if (inv.expiresAt <= now) pendingSeatInvites.delete(id);
  }
}

function toInt(v: any): number | null {
  const n = Number(v);
  return Number.isFinite(n) && n > 0 ? n : null;
}


const roomLockedSeats = new Map<number, Set<number>>();

function getLockedSeats(roomId: number): Set<number> {
  if (!roomLockedSeats.has(roomId)) roomLockedSeats.set(roomId, new Set<number>());
  return roomLockedSeats.get(roomId)!;
}

const roomAdminMutedSeats = new Map<number, Set<number>>();

function getAdminMutedSeats(roomId: number): Set<number> {
  if (!roomAdminMutedSeats.has(roomId)) roomAdminMutedSeats.set(roomId, new Set<number>());
  return roomAdminMutedSeats.get(roomId)!;
}

// ============================================================
// ROOM MUSIC (owner / room admin only)
// ============================================================
// The server is the single source of truth for what the room is listening to.
// It does NOT stream audio: it relays "track N of this queue, playing, at
// position P as of time T" and every client plays the same file from /uploads,
// so a late joiner drops into the song where it already is.

interface RoomMusicTrack {
  id: number;
  title: string;
  url: string;
}

interface RoomMusicState {
  hostId: number;
  hostName: string;
  tracks: RoomMusicTrack[];
  index: number;
  isPlaying: boolean;
  /** Playback position at `updatedAt`; add the elapsed time while playing. */
  positionMs: number;
  updatedAt: number;
}

const roomMusic = new Map<number, RoomMusicState>();

function sanitizeTracks(raw: any): RoomMusicTrack[] {
  if (!Array.isArray(raw)) return [];
  const out: RoomMusicTrack[] = [];
  for (const t of raw.slice(0, 100)) {
    const url = (t?.url ?? '').toString().trim();
    if (!url) continue;
    out.push({
      id: Number(t?.id) || 0,
      title: (t?.title ?? 'أغنية').toString().slice(0, 120),
      url,
    });
  }
  return out;
}

function buildMusicPayload(rid: number) {
  const st = roomMusic.get(rid);
  if (!st || st.tracks.length === 0) {
    return { roomId: rid, active: false, serverTime: Date.now() };
  }
  const elapsed = st.isPlaying ? Date.now() - st.updatedAt : 0;
  return {
    roomId: rid,
    active: true,
    hostId: st.hostId,
    hostName: st.hostName,
    tracks: st.tracks,
    index: st.index,
    track: st.tracks[st.index] ?? null,
    isPlaying: st.isPlaying,
    positionMs: Math.max(0, st.positionMs + elapsed),
    serverTime: Date.now(),
  };
}

function broadcastMusic(io: Server, rid: number) {
  io.to(`room:${rid}`).emit('room_music_state', buildMusicPayload(rid));
}

/** Owner / room admin / supervisor / platform super admin — same gate as the
 *  other room settings. Everyone else can listen but not control. */
async function canControlMusic(rid: number, uid: number): Promise<boolean> {
  await populateAdmins(rid);
  return getAdmins(rid).has(uid);
}

/** Freeze the current position so a pause/skip starts from the right place. */
function settleMusicPosition(st: RoomMusicState) {
  if (st.isPlaying) {
    st.positionMs = Math.max(0, st.positionMs + (Date.now() - st.updatedAt));
  }
  st.updatedAt = Date.now();
}

/** Nobody left in the room → drop the queue instead of leaking it forever. */
async function clearMusicIfRoomEmpty(io: Server, rid: number) {
  if (!roomMusic.has(rid)) return;
  try {
    const sockets = await io.in(`room:${rid}`).fetchSockets();
    if (sockets.length === 0) roomMusic.delete(rid);
  } catch (e) {
    console.warn('[music] room-empty check failed:', e);
  }
}

// ✅ Track voice participants per room (GLOBAL ONLY)
const voiceUsers = new Map<number, Set<number>>();
const getVoiceSet = (roomId: number) => {
  if (!voiceUsers.has(roomId)) voiceUsers.set(roomId, new Set<number>());
  return voiceUsers.get(roomId)!;
};

// #25/#31: which room a user is ACTUALLY connected to right now (as host or
// guest) — distinct from Room.ownerId, which only tells you rooms they own.
// The "live" badge on follow lists / other-user profiles must jump here, not
// to a room they own but aren't currently in.
const userCurrentRoom = new Map<number, number>();

// الدخول المخفي (2026-09-26): users who entered a room with HIDDEN_MODE on.
// Nobody in the room is told they came in or left, they are left out of the
// roster, and their "live in room" badge is not shown to others. The server
// still knows exactly where they are: every such entry is in room_entry_logs,
// which the dashboard reads.
const hiddenInRoom = new Map<number, Set<number>>();
const getHiddenSet = (roomId: number) => {
  if (!hiddenInRoom.has(roomId)) hiddenInRoom.set(roomId, new Set<number>());
  return hiddenInRoom.get(roomId)!;
};
export function isHiddenInRoom(userId: number, roomId: number): boolean {
  return hiddenInRoom.get(roomId)?.has(userId) ?? false;
}
/** Open room_entry_logs rows, closed (exitedAt) when the user leaves. */
const openEntryLogs = new Map<string, number>();

async function openEntryLog(uid: number, rid: number, hidden: boolean, lockBypass: string | null, invitedBy: number | null = null) {
  try {
    const row = await prisma.roomEntryLog.create({ data: { userId: uid, roomId: rid, hidden, lockBypass, invitedBy } });
    openEntryLogs.set(`${rid}:${uid}`, row.id);
  } catch (e) {
    console.warn('[entry-log] write failed', { uid, rid, e: (e as Error).message });
  }
}

function closeEntryLog(uid: number, rid: number) {
  const k = `${rid}:${uid}`;
  const id = openEntryLogs.get(k);
  if (id == null) return;
  openEntryLogs.delete(k);
  (prisma as any).roomEntryLog
    .update({ where: { id }, data: { exitedAt: new Date() } })
    .catch((e: Error) => console.warn('[entry-log] close failed', { uid, rid, e: e.message }));
}

/** Where a user is, as OTHER users may know it: hidden entries are not shown. */
export function getUserCurrentRoomId(userId: number): number | null {
  const rid = userCurrentRoom.get(userId) ?? null;
  if (rid != null && isHiddenInRoom(userId, rid)) return null;
  return rid;
}
export function getUserCurrentRoomIds(userIds: number[]): Map<number, number> {
  const out = new Map<number, number>();
  for (const id of userIds) {
    const rid = userCurrentRoom.get(id);
    if (rid && !isHiddenInRoom(id, rid)) out.set(id, rid);
  }
  return out;
}
/**
 * How many people are really in each room right now, for the room list.
 *
 * The list used to show `_count.members` — RoomMember rows, which outlive the
 * visit (the seat/room hold after a dropped socket lasts up to 12h), so rooms
 * nobody was in still showed people and visitors walked into empty rooms. This
 * counts users admitted to the room who still have a live socket; hidden
 * entries are left out, exactly as they are left out of the roster.
 *
 * "عدد الناس اللي في الغرف من بره مش العدد الحقيقي" (03/10): the card counted
 * userCurrentRoom + any live socket, the roster inside counted the sockets in
 * `room:<id>`, and the two drift (a socket still in an old room, a user whose
 * only live socket is elsewhere). Both now use [isLiveInRoom], so the number
 * outside is the list inside.
 */
function roomSocketUserIds(rid: number): Set<number> {
  const out = new Set<number>();
  const sids = _io?.sockets.adapter.rooms.get(`room:${rid}`);
  if (!sids) return out;
  for (const sid of sids) {
    const socket = _io!.sockets.sockets.get(sid);
    if (!socket?.connected) continue;
    const uid = Number(socket.data?.userId);
    if (Number.isFinite(uid) && uid > 0) out.add(uid);
  }
  return out;
}

/** In the room, as everyone else counts it: admitted to it (one room at a
 *  time), a socket in it right now, and not a hidden entry. */
function isLiveInRoom(uid: number, rid: number, socketsInRoom: Set<number>): boolean {
  return userCurrentRoom.get(uid) === rid && socketsInRoom.has(uid) && !isHiddenInRoom(uid, rid);
}

export function getLiveRoomCounts(): Map<number, number> {
  return new Map([...new Set(userCurrentRoom.values())].map(rid => [rid, visibleRoomCount(rid)]));
}

export function visibleRoomCount(roomId: number): number {
  return getLiveRoomUserIds(roomId).length;
}

/** The visible users live in a room (for the avatars on a room card). */
export function getLiveRoomUserIds(roomId: number): number[] {
  const inRoom = roomSocketUserIds(roomId);
  return Array.from(inRoom).filter((uid) => isLiveInRoom(uid, roomId, inRoom));
}

/** For guards that must know the truth (locked-room reads). */
export function isUserInRoom(userId: number, roomId: number): boolean {
  return userCurrentRoom.get(userId) === roomId;
}

export function getSeatedUserIds(roomId: number): number[] {
  return [...new Set(roomSeats.get(roomId)?.values() ?? [])].filter(uid => isUserInRoom(uid, roomId));
}

/**
 * May this user receive a room's audio and events? Found while testing on two
 * devices (2026-09-26): `user_joined_voice` and `init_room_seats` put the
 * socket in the room without asking, so someone the locked-room gate had just
 * refused still joined the voice mesh and heard everyone.
 *
 * Admitted by `join_room` → yes. Otherwise wait briefly, because the app sends
 * `join_room` and then `user_joined_voice` back to back and the gate is async;
 * still not admitted → only if the room is not PIN-locked (or is theirs).
 */
/** Voice joins refused because the user was not admitted yet (`rid:uid`).
 *  Completed by `join_room` once the PIN / hidden entry lets them in — the app
 *  announces voice once, before the PIN prompt, and never again. */
const deferredVoice = new Set<string>();

/**
 * Where to relay a WebRTC offer/answer/candidate, or null to drop it.
 *
 * Signalling used to be relayed to any user id, whatever room either side was
 * in. Someone who left room A for room B still had A's mics offering to them
 * (their links to him were recovering), his phone answered, and A's voice
 * played in B: "الناس اللي بتخرج من الروم وتدخل روم تاني بيسمعوا كلام الروم
 * اللي كانوا فيه" (29/09). Both ends must now be inside the room the message
 * is for. Every client build sends `roomId` with these.
 */
const droppedRelays = { count: 0, lastLog: 0 };
function voiceRelayTarget(from: number | undefined, to: any, roomId: any): string | null {
  if (to == null || !from) return null;
  const rid = toInt(roomId);
  const target = toInt(to);
  // Mesh signalling for a LiveKit room is a leftover mesh engine on the phone
  // (29/09, after every room moved): it built direct links beside LiveKit —
  // the room heard twice, a user who had left still heard it, and the rebuild
  // loops that precede the native crashes. The room's audio is LiveKit's.
  if (rid && isLiveKitRoom(rid)) return null;
  if (rid && target && userCurrentRoom.get(from) === rid && userCurrentRoom.get(target) === rid) {
    return String(to);
  }
  droppedRelays.count++;
  const now = Date.now();
  if (now - droppedRelays.lastLog > 60_000) {
    console.log('[voice relay] dropped cross-room signalling', {
      count: droppedRelays.count, from, to, rid,
      fromRoom: userCurrentRoom.get(from) ?? null,
      toRoom: target ? userCurrentRoom.get(target) ?? null : null,
    });
    droppedRelays.lastLog = now;
    droppedRelays.count = 0;
  }
  return null;
}

export function mayPublish(uid: number, rid: number): boolean {
  return userCurrentRoom.get(uid) === rid && seatHolders(getSeats(rid)).has(uid);
}

export async function mayListen(uid: number, rid: number): Promise<boolean> {
  for (let i = 0; i < 40 && userCurrentRoom.get(uid) !== rid; i++) {
    await new Promise((r) => setTimeout(r, 100));
  }
  const current = userCurrentRoom.get(uid);
  if (current === rid) return true;
  // In ANOTHER room now: this is a late request for a room they already left
  // (a voice join still waiting above while they switched rooms). Letting it
  // through put the socket back into the old room and its voice set, and the
  // phone peered with the old room's mics — "بيسمعوا كلام الروم اللي كانوا
  // فيه وخرجوا" (29/09).
  if (current != null) return false;
  const room = await prisma.room
    .findUnique({ where: { id: rid }, select: { isLocked: true, accessCode: true, ownerId: true, isActive: true } })
    .catch(() => null);
  if (!room?.isActive) return false;
  return !(room.isLocked && room.accessCode) || room.ownerId === uid;
}

/**
 * Tell a just-banned user and drop their live connections.
 *
 * The ban controllers used to `io.emit('user_banned', …)` — a broadcast to
 * every connected client, which told the whole app who had been banned and
 * why, and which no client listened to anyway. This targets the banned user's
 * own room and then disconnects them so they can't keep using the socket they
 * already hold.
 */
export async function kickBannedUser(
  userId: number,
  reason: string | null,
  banExpiresAt: Date | null,
): Promise<void> {
  if (!_io || !userId) return;
  try {
    _io.to(`user:${userId}`).emit('user_banned', { userId, reason, banExpiresAt });
    const sockets = await _io.in(`user:${userId}`).fetchSockets();
    for (const s of sockets) s.disconnect(true);
    // A ban is not a dropped connection: skip the disconnect grace window and
    // free their seat / room slot right now.
    cancelPendingRelease(userId);
    releaseUserFromRooms(_io, userId, 'ban');
  } catch (e) {
    console.warn('[kickBannedUser] failed:', e);
  }
}

// ── Online presence: userId -> set of live socket ids. A user is "online"
// while they have >=1 connected socket. Returns true when the online state
// actually flipped, so callers only broadcast on real transitions. ──
const onlineSockets = new Map<number, Set<string>>();
function markOnline(uid: number, sid: string): boolean {
  let set = onlineSockets.get(uid);
  if (!set) { set = new Set(); onlineSockets.set(uid, set); }
  const wasOffline = set.size === 0;
  set.add(sid);
  return wasOffline;
}
function markOffline(uid: number, sid: string): boolean {
  const set = onlineSockets.get(uid);
  if (!set) return false;
  set.delete(sid);
  if (set.size === 0) { onlineSockets.delete(uid); return true; }
  return false;
}
function getOnlineUserIds(): number[] {
  return Array.from(onlineSockets.keys());
}
function isUserOnline(uid: number): boolean {
  return onlineSockets.has(uid);
}

function getSeats(roomId: number): LeasedSeats {
  const old = roomSeats.get(roomId);
  if (old instanceof LeasedSeats) return old;
  const seats = new LeasedSeats(uid => sessionFor(uid)?.id ?? '', sessionSeat);
  const restored = roomLeases.get(roomId);
  for (const [sn, uid] of old ?? []) {
    seats.set(sn, uid);
    const lease = restored?.get(sn);
    if (lease) seats.leases.set(sn, lease);
  }
  roomSeats.set(roomId, seats);
  roomLeases.set(roomId, seats.leases);
  return seats;
}

function releaseSeat(io: Server, rid: number, sn: number, uid: number, reason: string) {
  const seats = getSeats(rid);
  if (seats.get(sn) !== uid) return;
  seats.delete(sn);
  getMuted(rid).delete(uid);
  roomMuteChangedAt.get(rid)?.delete(uid);
  endBroadcast(uid).catch(() => {});
  console.log('[seat release]', { rid, sn, uid, reason });
  io.to(`room:${rid}`).emit('seat_updated', {
    seatId: sn, seatNumber: sn, userId: null, micEnabled: false, isSpeaking: false, isMuted: true,
  });
  io.to(`room:${rid}`).emit('seat_released', { roomId: rid, seatNumber: sn, userId: uid, reason });
  void publishGuard.sync(rid);
}

/**
 * The room's mic count shrank: free every seat above the new max (the DB row is
 * already updated by the caller), and forget locks / admin-mutes / approvals
 * that pointed at seats which no longer exist.
 */
export function applyMaxSeats(io: Server, rid: number, newMax: number) {
  const seats = getSeats(rid);
  for (const [sn, uid] of seatsAboveMax(seats.entries(), newMax)) {
    releaseSeat(io, rid, sn, uid, 'seat_count_reduced');
    io.to(`user:${uid}`).emit('removed_from_seat', { roomId: rid });
  }
  for (const sn of Array.from(getLockedSeats(rid))) if (sn > newMax) getLockedSeats(rid).delete(sn);
  for (const sn of Array.from(getAdminMutedSeats(rid))) if (sn > newMax) getAdminMutedSeats(rid).delete(sn);
  // Mic approvals are per user, not per seat; a user who lost their seat keeps
  // none so they must ask again only when the room requires it.
  void publishGuard.sync(rid);
  emitRoomState(io, rid).catch(console.error);
}

function sweepSeatLeases(io: Server) {
  const now = Date.now();
  for (const rid of roomSeats.keys()) {
    const seats = getSeats(rid);
    let changed = false;
    for (const [sn, lease] of seats.leases) {
      if (lease.leaseExpiresAt <= now) {
        releaseSeat(io, rid, sn, lease.userId, 'lease_expired');
        endRoomSession(lease.userId, 'lease_expired');
        if (!roomSocketUserIds(rid).has(lease.userId)) releaseUserFromRooms(io, lease.userId, 'lease_expired');
        changed = true;
      } else if (now - lease.lastHeartbeat > SEAT_STALE_MS) {
        changed = seats.hold(lease.userId) || changed;
      }
    }
    if (changed) { void publishGuard.sync(rid); emitRoomState(io, rid).catch(console.error); }
  }
}

function getMuted(roomId: number): Map<number, boolean> {
  if (!roomMuted.has(roomId)) roomMuted.set(roomId, new Map());
  return roomMuted.get(roomId)!;
}

// Last time the SERVER changed a user's mute state (per room). The heartbeat
// reconcile ignores the phone's report for a grace period after a change.
const roomMuteChangedAt = new Map<number, Map<number, number>>();
function markMuteChanged(roomId: number, uid: number): void {
  let m = roomMuteChangedAt.get(roomId);
  if (!m) roomMuteChangedAt.set(roomId, (m = new Map()));
  m.set(uid, Date.now());
}
function muteChangedAt(roomId: number, uid: number): number | undefined {
  return roomMuteChangedAt.get(roomId)?.get(uid);
}
function setMuted(roomId: number, uid: number, muted: boolean): void {
  getMuted(roomId).set(uid, muted);
  markMuteChanged(roomId, uid);
}

/** Force-mute (REST) is enforced in memory too: seat mute state + snapshot. */
export async function applyForceMuteLive(rid: number, userId: number, isMuted: boolean): Promise<void> {
  const io = _io;
  if (isMuted) {
    setMuted(rid, userId, true);
    getVoiceSet(rid).delete(userId);
  } else {
    markMuteChanged(rid, userId); // lifting a force-mute leaves the user muted until they unmute themselves
  }
  if (!io) return;
  let seatNumber: number | null = null;
  for (const [num, occ] of getSeats(rid).entries()) if (occ === userId) { seatNumber = num; break; }
  if (seatNumber != null) {
    io.to(`room:${rid}`).emit('seat_mute_changed', {
      roomId: rid, seatNumber, userId, isMuted: getMuted(rid).get(userId) ?? true, forced: isMuted,
    });
  }
  await emitVoiceUsers(io, rid).catch(console.error);
  await emitRoomState(io, rid).catch(console.error);
}

function getQueue(roomId: number): number[] {
  if (!roomMicQueue.has(roomId)) roomMicQueue.set(roomId, []);
  return roomMicQueue.get(roomId)!;
}

const micApprovals = new Map<number, Set<number>>();
function grantMicApproval(rid: number, uid: number) {
  if (!micApprovals.has(rid)) micApprovals.set(rid, new Set());
  micApprovals.get(rid)!.add(uid);
}

async function roomSettings(roomId: number) {
  const [room, blocks] = await Promise.all([
    (prisma as any).room.findUnique({ where: { id: roomId }, select: { chatLocked: true, micRequestRequired: true } }),
    (prisma as any).roomChatBlock.findMany({ where: { roomId }, select: { userId: true }, orderBy: { userId: 'asc' } }),
  ]);
  return { roomId, chatLocked: room?.chatLocked ?? false, chatBlockedUserIds: blocks.map((b: { userId: number }) => b.userId) as number[], micRequestRequired: room?.micRequestRequired ?? false };
}

function chatRejection(settings: { chatLocked: boolean; chatBlockedUserIds: number[] }, uid: number, admin: boolean) {
  if (settings.chatBlockedUserIds.includes(uid)) return { code: 'CHAT_BLOCKED', message: 'تم منعك من الكتابة في هذه الغرفة' };
  if (settings.chatLocked && !admin) return { code: 'CHAT_LOCKED', message: 'الكتابة مقفولة في الغرفة حاليًا' };
  return null;
}

async function emitMicQueue(io: Server, rid: number, recipient?: AuthenticatedSocket) {
  try {
    const queue = getQueue(rid).filter(uid => !isHiddenInRoom(uid, rid) && isUserInRoom(uid, rid) && roomSocketUserIds(rid).has(uid));
    const users = await prisma.user.findMany({ where: { id: { in: queue } }, select: { id: true, name: true, avatarUrl: true } });
    const byId = new Map(users.map(u => [u.id, u]));
    const entries = queue.map(userId => ({ userId, name: byId.get(userId)?.name ?? 'مستخدم', avatar: byId.get(userId)?.avatarUrl ?? null }));
    (recipient ?? io.to(`room:${rid}`)).emit('mic_queue_updated', { roomId: rid, queue, entries });
  } catch (e) { console.warn('[mic queue]', e); }
}

/** Find the Cairo midnight boundary, including DST days, using the shared day helper. */
function cairoDayStart(now = new Date()): Date {
  const day = cairoDay(now);
  let lo = now.getTime() - 27 * 60 * 60 * 1000;
  let hi = now.getTime();
  while (hi - lo > 1) {
    const mid = Math.floor((lo + hi) / 2);
    if (cairoDay(new Date(mid)) === day) hi = mid; else lo = mid;
  }
  return new Date(hi);
}

async function roomTopSupporters(roomId: number) {
  const now = new Date();
  const rows = await prisma.giftTransaction.groupBy({
    by: ['senderId'], where: { roomId, createdAt: { gte: cairoDayStart(now), lte: now } },
    _sum: { paidCoins: true }, orderBy: [{ _sum: { paidCoins: 'desc' } }, { senderId: 'asc' }], take: 2,
  });
  const users = await prisma.user.findMany({ where: { id: { in: rows.map(r => r.senderId) } }, select: { id: true, name: true, avatarUrl: true } });
  const byId = new Map(users.map(u => [u.id, u]));
  // Hidden entry affects presence only, never the sender's gift contributions.
  return rows.map(r => ({ userId: r.senderId, name: byId.get(r.senderId)?.name ?? 'مستخدم', avatar: byId.get(r.senderId)?.avatarUrl ?? null, amount: r._sum.paidCoins ?? 0 }));
}

/** Observe the committed gift outbox's broadcast without changing the gift worker. */
function observeRoomGifts(io: Server) {
  const pending = new Map<number, { timer?: NodeJS.Timeout; dirty: boolean; running: boolean; last: number }>();
  const adapter = io.sockets.adapter;
  const broadcast = adapter.broadcast.bind(adapter);
  function schedule(roomId: number) {
    let state = pending.get(roomId);
    if (!state) { state = { dirty: false, running: false, last: 0 }; pending.set(roomId, state); }
    state.dirty = true;
    if (state.timer || state.running) return;
    const current = state;
    current.timer = setTimeout(async () => {
      current.timer = undefined;
      current.running = true;
      current.dirty = false;
      try {
        const items = await roomTopSupporters(roomId);
        current.last = Date.now();
        io.to(`room:${roomId}`).emit('room_top_supporters', { roomId, items });
      } catch (e) { console.warn('[room supporters]', e); }
      finally {
        current.running = false;
        if (current.dirty) schedule(roomId);
        else {
          current.timer = setTimeout(() => {
            current.timer = undefined;
            if (current.dirty) schedule(roomId); else pending.delete(roomId);
          }, 3000);
          current.timer.unref?.();
        }
      }
    }, Math.max(0, current.last + 3000 - Date.now()));
    current.timer.unref?.();
  }
  adapter.broadcast = (packet, options) => {
    broadcast(packet, options);
    if (packet.data?.[0] === 'gift_sent') {
      const rid = toInt(packet.data[1]?.roomId);
      if (rid) schedule(rid);
    }
  };
}

/// A18 — قفل مايك / فتح مايك / كتم / فك كتم for a PLATFORM admin, in any room
/// including a super admin's.
///
/// Deliberately NOT done by widening [getAdmins]: that set also gates
/// `remove_from_seat` and room moderation, and the client was explicit that a
/// platform admin's powers are the ban durations plus these four mic controls —
/// nothing else. So this is a separate, narrower check used only by `seat_lock`
/// and `set_seat_mute`.
async function canControlMic(roomId: number, userId: number): Promise<boolean> {
  if (getAdmins(roomId).has(userId)) return true;
  try {
    const u = await (prisma as any).user.findUnique({
      where: { id: userId },
      select: { isAdmin: true, isSuperAdmin: true },
    });
    return Boolean(u?.isAdmin || u?.isSuperAdmin);
  } catch (e) {
    console.warn('canControlMic lookup failed:', e);
    return false;
  }
}

function getAdmins(roomId: number): Set<number> {
  if (!roomAdmins.has(roomId)) roomAdmins.set(roomId, new Set());
  return roomAdmins.get(roomId)!;
}

function cleanupRoomStateIfEmpty(roomId: number) {
  const seats = roomSeats.get(roomId);
  const queue = roomMicQueue.get(roomId);
  const voice = voiceUsers.get(roomId);
  const hasSeats = (seats?.size ?? 0) > 0;
  const hasQueue = (queue?.length ?? 0) > 0;
  const hasVoice = (voice?.size ?? 0) > 0;
  if (hasSeats || hasQueue || hasVoice) return;

  roomSeats.delete(roomId);
  roomLeases.delete(roomId);
  roomMuted.delete(roomId);
  roomMuteChangedAt.delete(roomId);
  roomMicQueue.delete(roomId);
  roomAdmins.delete(roomId);
  roomLockedSeats.delete(roomId);
  roomAdminMutedSeats.delete(roomId);
  voiceUsers.delete(roomId);
  adminCacheTTL.delete(roomId);
}

const adminCacheTTL = new Map<number, number>(); // rid -> timestamp
const ADMIN_CACHE_DURATION_MS = 0; // always fresh

async function populateAdmins(roomId: number) {
  const now = Date.now();
  const lastPopulated = adminCacheTTL.get(roomId) ?? 0;
  if (now - lastPopulated < ADMIN_CACHE_DURATION_MS && getAdmins(roomId).size > 0) return;
  
  const admins = new Set<number>();

  // ✅ include real room owner always
  const room = await prisma.room.findUnique({
    where: { id: roomId },
    select: { ownerId: true },
  });
  if (room?.ownerId) admins.add(room.ownerId);

  // include admins from roomMember table
  const members = await prisma.roomMember.findMany({
    where: { roomId },
    select: { userId: true, role: true },
  });
  for (const m of members) {
    // Supervisors get admin-level powers in the room (server still blocks them
    // from acting on real admins/owner).
    if (m.role === 'owner' || m.role === 'admin' || m.role === 'supervisor') {
      admins.add(m.userId);
    }
  }

  // Group 11: platform super admins have admin powers in EVERY room
  // (HTTP moderation endpoints still rank them above the owner).
  try {
    const supers = await (prisma as any).user.findMany({
      where: { isSuperAdmin: true },
      select: { id: true },
    });
    for (const s of supers) admins.add(s.id);
  } catch (e) {
    console.warn('populateAdmins super-admin lookup failed:', e);
  }

  roomAdmins.set(roomId, admins);
}

// Monotonic per-room sequence stamped on every room_seats_state at EMIT time,
// so a client can drop an older snapshot that arrives after a newer one.
const roomSeatsSeq = new Map<number, number>();
function nextSeatsSeq(rid: number): number {
  const n = (roomSeatsSeq.get(rid) ?? 0) + 1;
  roomSeatsSeq.set(rid, n);
  return n;
}

const SEATED_USER_SELECT = {
  id: true,
  name: true,
  avatarUrl: true,        // 🔥 ADD THIS
  displayId: true,
  vipLevel: true,
  vipExpiresAt: true,
  relationId: true,
  avatarFrameUrl: true,
  activeFrameId: true,
  // `meta` = the frame's inner-hole guides from لوحة التحكم, so the
  // client can seat the avatar exactly inside the ring whatever the
  // artwork's padding or decoration is (client: "دائرة الاطار من الداخل
  // على حرف المايك والصورة ايا كان حجمه وايا كانت زخرفته").
  activeFrame: { select: { assetUrl: true, meta: true } },
  // Staff immunity: the room never offers moderation against these.
  isAdmin: true,
  isSuperAdmin: true,
  level: true,
} as const;

// Per-process id: the app resets its room_seats_state seq tracking when it changes (seq restarts at 1 after a restart).
const BOOT_ID = `${Date.now().toString(36)}${Math.random().toString(36).slice(2, 10)}`;

async function emitRoomState(io: Server, rid: number, recipient?: AuthenticatedSocket) {
  // make sure admins are populated
  let adminsSet = getAdmins(rid);
  if (adminsSet.size === 0) {
    await populateAdmins(rid);
    adminsSet = getAdmins(rid);
  }
  // Occupants used only to know whom to load; the map that is actually sent is
  // re-read right before emitting so a slow query can't publish a stale seat map.
  const seatsForLookup = new Map([...getSeats(rid)].filter(([, uid]) => !isHiddenInRoom(uid, rid)));

    // Build FULL seat list (1..maxSeats), not only occupied seats
  const room = await prisma.room.findUnique({
    where: { id: rid },
    select: { ownerId: true, maxSeats: true },
  });

  const maxSeats = room?.maxSeats ?? 8;

  // fetch all users who are seated (to avoid N queries)
  const seatedUserIds = Array.from(new Set(Array.from(seatsForLookup.values())));
  const seatedUsers = seatedUserIds.length
    ? await prisma.user.findMany({
        where: { id: { in: seatedUserIds } },
        select: SEATED_USER_SELECT,
      })
    : [];

  const usersById = new Map(seatedUsers.map(u => [u.id, u]));
  const relationIds = Array.from(new Set(seatedUsers.map((u: any) => u.relationId).filter((id: any) => !!id)));
  const relations = relationIds.length
    ? await prisma.relation.findMany({
      where: { id: { in: relationIds } },
      include: {
        user1: { select: { id: true, name: true, avatarUrl: true } },
        user2: { select: { id: true, name: true, avatarUrl: true } },
      },
    })
    : [];
  const relationsById = new Map(relations.map((rel) => [rel.id, rel]));

  const frameMap = new Map<number, string | null>();
  // Inner-hole guides for the equipped frame, keyed the same way. Only an
  // `activeFrame` (a real store product) carries them; the legacy free-text
  // `avatarFrameUrl` has none, and the client then uses its own default.
  const frameMetaMap = new Map<number, any>();

await Promise.all(
  seatedUsers.map(async (u) => {
    const frame = u.activeFrame?.assetUrl ?? u.avatarFrameUrl ?? null;
    frameMap.set(u.id, frame);
    frameMetaMap.set(u.id, (u.activeFrame as any)?.meta ?? null);
  })
);

  const adminMutedSet = getAdminMutedSeats(rid);
  const settings = await roomSettings(rid);
  const topSupporters = await roomTopSupporters(rid);
  const cpLinks = await cpSeatLinks(seatsForLookup).catch(() => []);

  // Occupants who arrived while we awaited have no user row yet: load them
  // once (same select) so they never render with a null name/avatar, and read
  // which occupants are force-muted for the snapshot.
  const currentOccupants = [...new Set([...getSeats(rid)].filter(([, uid]) => !isHiddenInRoom(uid, rid)).map(([, uid]) => uid))];
  const missingIds = currentOccupants.filter(id => !usersById.has(id));
  if (missingIds.length) {
    const extra = await prisma.user.findMany({ where: { id: { in: missingIds } }, select: SEATED_USER_SELECT }).catch(() => []);
    for (const u of extra) {
      usersById.set(u.id, u as any);
      frameMap.set(u.id, (u as any).activeFrame?.assetUrl ?? (u as any).avatarFrameUrl ?? null);
      frameMetaMap.set(u.id, (u as any).activeFrame?.meta ?? null);
    }
  }
  const forceMutedIds = new Set<number>();
  if (currentOccupants.length) {
    const fmRows = await prisma.roomMember
      .findMany({ where: { roomId: rid, userId: { in: currentOccupants }, forceMuted: true }, select: { userId: true, forceMuted: true } })
      .catch(() => [] as { userId: number; forceMuted?: boolean }[]);
    for (const r of fmRows) if (r.forceMuted === true) forceMutedIds.add(r.userId);
  }

  // ---- Build from the CURRENT state, synchronously, right before emitting ----
  const locked = getLockedSeats(rid);
  const seatsMap = new Map([...getSeats(rid)].filter(([, uid]) => !isHiddenInRoom(uid, rid)));
  const mutedMap = getMuted(rid);
  const seatDetails = Array.from({ length: maxSeats }, (_, i) => {
    const seatNumber = i + 1;
    const occupant = seatsMap.get(seatNumber) ?? null;
    const u = occupant ? usersById.get(occupant) : null;
    const rel = u?.relationId ? relationsById.get(u.relationId) : null;
    const relationPartner = rel
      ? (rel.user1Id === u?.id ? rel.user2 : rel.user1)
      : null;

    return {
      seatNumber,
      userId: occupant,
      username: u?.name ?? null,
      displayId: u?.displayId ?? null,
      vipLevel: u?.vipLevel ?? 0,
      // The same VIP name style the chat shows (colour AND gradient), so the
      // name under the mic matches (@426: «لون الاسم لم يظهر تحت المايك»).
      nameColor: nameColorSync(u?.vipLevel, u?.vipExpiresAt),
      nameGradient: u?.vipExpiresAt && new Date(u.vipExpiresAt).getTime() <= Date.now()
        ? null
        : vipStyleSync(u?.vipLevel).nameGradient,
      avatarUrl: u?.avatarUrl ?? null,
  avatarFrameUrl: occupant ? frameMap.get(occupant) ?? null : null, // ✅ ADD
      frameImageUrl: occupant ? frameMap.get(occupant) ?? null : null,
      frameMeta: occupant ? frameMetaMap.get(occupant) ?? null : null,
      isPlatformStaff: Boolean((u as any)?.isAdmin || (u as any)?.isSuperAdmin),
      activeFrameId: u?.activeFrameId ?? null,
      relationPartner,
      level: u?.level ?? 1,
      status: occupant ? getSeats(rid).leases.get(seatNumber)?.status ?? 'occupied' : null,
      leaseExpiresAt: occupant ? getSeats(rid).leases.get(seatNumber)?.leaseExpiresAt ?? null : null,
      sessionId: occupant ? getSeats(rid).leases.get(seatNumber)?.sessionId ?? null : null,
      isMuted: occupant ? (mutedMap.get(occupant) ?? true) : true,
      forceMuted: occupant ? forceMutedIds.has(occupant) : false,
      isLocked: locked.has(seatNumber),
    };
  });

  const adminList = Array.from(adminsSet).filter(uid => !isHiddenInRoom(uid, rid));

  // CP partners on the mics and the effect their level earns (item 11). The
  // app draws it only for neighbouring seats; a snapshot without the link is
  // what removes it (cpLinks is computed above, before the synchronous build).
  const seq = nextSeatsSeq(rid);
  (recipient ?? io.to(`room:${rid}`)).emit('room_seats_state', {
    ...settings,
    seq,
    bootId: BOOT_ID,
    membersCount: visibleRoomCount(rid),
    topSupporters,
    roomId: rid,
    ownerId: room?.ownerId ?? 0,
    admins: adminList,
    adminIds: adminList,
    maxSeats,
    lockedSeats: Array.from(locked.values()),
    mutedSeats: Array.from(adminMutedSet.values()),
    seats: seatDetails,
    cpLinks,
  });

  // Every seat change lands here, and a seat change IS a voice-topology change
  // (see voiceSnapshot): someone just became, or stopped being, a speaker that
  // the listeners need a connection to.
  if (recipient) recipient.emit('voice_users', voiceSnapshot(rid));
  else await emitVoiceUsers(io, rid);
  void publishGuard.sync(rid);
}

/**
 * Who is in voice, and which of them hold a mic.
 *
 * `speakers` is the set of seat occupants. It is what lets the client stop
 * building a FULL mesh: a listener only needs a connection to people who can
 * actually produce audio, and two listeners have nothing to send each other.
 * Without it every member peered with every other member — 190 connections in
 * a room of 20, 19 on every phone — which is well past what a mid-range
 * Android on mobile data can hold, and the direct cause of "بعض المستخدمين
 * يسمعون وبعضهم لا" as rooms filled up.
 *
 * Old clients ignore the extra field and keep the full mesh; new clients fall
 * back to it if the field is missing. Either way the two sides of a pair make
 * the same decision from the same snapshot, which is what keeps them agreeing
 * on whether a connection should exist.
 */
function voiceSnapshot(rid: number) {
  return {
    roomId: rid,
    users: getLiveRoomUserIds(rid),
    membersCount: visibleRoomCount(rid),
    // A room on LiveKit has no mesh: nobody is a mesh "speaker", so a mesh
    // engine still alive on a phone (every build up to 1.0.37 keeps its
    // handlers after the room moved) builds no links and drops the ones it
    // has. The LiveKit engine and the room UI read `users` only.
    speakers: isLiveKitRoom(rid) ? [] : Array.from(new Set(getSeats(rid).values())).filter(uid => getLiveRoomUserIds(rid).includes(uid)),
  };
}

/**
 * Which rooms are on LiveKit, cached: asked for every relayed ICE candidate,
 * so it must not hit the database. Refreshed every 10 s — the same delay the
 * admin's switch (scripts/voice-engine.sh) already has on the phones.
 */
let voiceSettingsCache: Record<string, string> | null = null;
let voiceSettingsAt = 0;
function isLiveKitRoom(rid: number): boolean {
  const now = Date.now();
  if (now - voiceSettingsAt > 10_000) {
    voiceSettingsAt = now;
    readSettings()
      .then((s) => { voiceSettingsCache = s; })
      .catch((e) => console.warn('[voice] settings refresh failed:', (e as Error).message));
  }
  return !!voiceSettingsCache && voiceEngineForRoom(voiceSettingsCache, rid) === 'livekit';
}

/** Only seat holders may publish on the SFU (see livekitPublishGuard). */
const publishGuard = createPublishGuard({
  api: liveKitRoomApiFromEnv(),
  // A held seat keeps its voice (owner rule since 2026-10-04: a dropped connection never costs the mic).
  seatedUserIds: (rid) => seatHolders(getSeats(rid)),
  isLiveKitRoom,
});
const PUBLISH_SWEEP_MS = 5_000;
// Restored seats land at start-up; give phones time to rejoin before judging.
const PUBLISH_SWEEP_START_DELAY_MS = 30_000;

function startPublishGuardSweep() {
  let running = false;
  setTimeout(() => {
    setInterval(() => {
      if (running) return;
      running = true;
      publishGuard.sweep().finally(() => { running = false; });
    }, PUBLISH_SWEEP_MS).unref?.();
  }, PUBLISH_SWEEP_START_DELAY_MS).unref?.();
}

async function emitVoiceUsers(io: Server, rid: number) {
  io.to(`room:${rid}`).emit('voice_users', voiceSnapshot(rid));
}

/**
 * Everyone currently connected to a room, derived from socket.io's own room
 * membership. Clients had no way to learn who was already present — they only
 * saw `user_joined` for people arriving after them — so lists like the
 * "دعوة إلى المقعد" picker showed nothing but the viewer themselves.
 */
async function buildRoomUsers(io: Server, rid: number, viewerId?: number) {
  const sockets = await io.in(`room:${rid}`).fetchSockets();
  const inRoom = new Set(
    sockets.map((s) => Number((s.data as any)?.userId)).filter((n) => Number.isFinite(n) && n > 0),
  );
  // Same visible presence as the room card, including for a hidden viewer.
  const ids = Array.from(inRoom).filter((n) => isLiveInRoom(n, rid, inRoom));
  if (ids.length === 0) return [];

  const users = await prisma.user.findMany({
    where: { id: { in: ids } },
    select: { id: true, name: true, avatarUrl: true, displayId: true, level: true, vipLevel: true },
  });
  return users.map((u) => ({
    userId: u.id,
    username: u.name ?? (u.displayId ? `#${u.displayId}` : 'مستخدم'),
    avatarUrl: u.avatarUrl ?? null,
    displayId: u.displayId ?? null,
    level: u.level ?? 1,
    vipLevel: u.vipLevel ?? 0,
    nameColor: nameColorSync(u.vipLevel),
  }));
}

/**
 * The شارات a user carries into the chat and the entrance line.
 *
 * C11 — this used to return ACHIEVEMENT icons, which are a different thing
 * entirely: the badge a user bought in the store and equipped never appeared
 * anywhere in the room, while an achievement they never chose did. The store
 * sells type BADGE and the profile has a شارات tab to equip them; those are
 * what belongs here.
 *
 * Expired items are excluded — every product carries a term now, and a lapsed
 * badge must stop showing the moment it lapses, not at the next login.
 *
 * Capped at three — a chat bubble is not a trophy cabinet, and the row has to
 * stay on one line next to the VIP and LV chips.
 */
async function userBadgeIcons(userId: number, take = 3): Promise<string[]> {
  try {
    const now = new Date();
    const owned = {
      userId,
      item: { type: 'BADGE' },
      OR: [{ expiresAt: null }, { expiresAt: { gt: now } }],
    };
    const select = {
      include: { item: { select: { assetUrl: true } } },
      orderBy: { acquiredAt: 'desc' as const },
      take,
    };

    // Equipped first — a user who chose which badges to wear gets exactly
    // those.
    let rows = await (prisma as any).userItem.findMany({
      where: { ...owned, isActive: true },
      ...select,
    });

    // …but grantLevelRewards creates every granted item with isActive:false
    // (vip.service.ts), and nothing auto-equips. So a user who never opened
    // the شارات tab owns his tier's badges and wears none, and reading only
    // the active rows showed him NOTHING — the same empty row this item was
    // raised about. Fall back to what he owns, newest first, which is also
    // what the profile badge row displays.
    if (rows.length === 0) {
      rows = await (prisma as any).userItem.findMany({ where: owned, ...select });
    }

    return rows
      .map((r: any) => r?.item?.assetUrl)
      .filter((u: unknown): u is string => typeof u === 'string' && u.length > 0);
  } catch (e) {
    // Badges are decoration: never let them break a message or an entrance.
    console.warn('[userBadgeIcons] failed:', (e as Error).message);
    return [];
  }
}

// ── Disconnect grace window ────────────────────────────────────────────────
// A dropped socket is NOT the same thing as leaving the room. Phones suspend
// the app on screen lock / app switch and the OS kills the websocket within
// seconds, so tearing the seat down on `disconnect` is what made users fall
// out of rooms they never left. Instead we hold their seat / room membership
// for a grace window and only release it if they don't come back.
// An explicit `leave_room` still releases everything immediately.
//
// The window is deliberately long. At two minutes the hold "worked but not for
// long" — a user who put the phone down, took a call or answered a message came
// back to find himself out of the room and off his seat. The client rule is
// that membership ends when the user LEAVES, not when the OS decides to drop a
// socket, so the hold now spans a whole session (12h, overridable via
// ROOM_DISCONNECT_GRACE_MS). `leave_room`, a kick and a ban all still release
// everything immediately, and the timer is a safety net for a process that is
// killed and never comes back.
const DISCONNECT_GRACE_MS = Number(process.env.ROOM_DISCONNECT_GRACE_MS ?? 12 * 60 * 60 * 1000);
const pendingRoomRelease = new Map<number, NodeJS.Timeout>();

function cancelPendingRelease(uid: number) {
  const t = pendingRoomRelease.get(uid);
  if (!t) return;
  clearTimeout(t);
  pendingRoomRelease.delete(uid);
  console.log('[disconnect grace cancelled]', { uid });
}

/** Hold a disconnected user's seat / room for the grace window. */
function holdForReconnect(io: Server, uid: number) {
  cancelPendingRelease(uid);
  const rid = userCurrentRoom.get(uid);
  const seats = rid ? getSeats(rid) : null;
  const lease = [...(seats?.leases.values() ?? [])].find(l => l.userId === uid);
  if (lease && seats?.hold(uid) && rid) {
    void publishGuard.sync(rid);
    emitRoomState(io, rid).catch(console.error);
  }
  const delay = lease ? Math.max(0, lease.leaseExpiresAt - Date.now()) : DISCONNECT_GRACE_MS;
  const timer = setTimeout(() => {
    pendingRoomRelease.delete(uid);
    if (lease) { sweepSeatLeases(io); return; }
    // Safety net for the case where they reconnected but never re-joined
    // the room (app relaunched onto the home screen): only a socket that
    // is actually back inside the room keeps the seat. A real re-join
    // already cancelled this timer.
    hasLiveRoomSocket(io, uid)
      .then((back) => {
        if (back) return;
        releaseUserFromRooms(io, uid);
      })
      .catch(() => releaseUserFromRooms(io, uid));
  }, delay);
  timer.unref?.();
  pendingRoomRelease.set(uid, timer);
}

/** A connected socket of `uid` inside room:<rid>, other than `exceptSid`. */
function liveRoomSocketOf(uid: number, rid: number, exceptSid?: string): AuthenticatedSocket | undefined {
  for (const sid of _io?.sockets.adapter.rooms.get(`room:${rid}`) ?? []) {
    if (sid === exceptSid) continue;
    const s = _io!.sockets.sockets.get(sid) as AuthenticatedSocket | undefined;
    if (s?.connected && Number(s.data?.userId) === uid) return s;
  }
  return undefined;
}

function sessionSocketLive(uid: number, rid: number): boolean {
  const sid = sessionFor(uid)?.socketId;
  const s = sid ? _io?.sockets.sockets.get(sid) : undefined;
  return !!s?.connected && s.rooms.has(`room:${rid}`);
}

/**
 * Proof of life from `socket` (see livenessAction in seatLease.ts): renew the
 * user's seat lease, first rebinding the room session to this socket when it
 * points at a socket that is gone. A seat that was "held" goes back to
 * occupied for the whole room right away.
 */
function applyLiveness(io: Server, socket: AuthenticatedSocket, uid: number, rid: number, why: string) {
  const session = sessionFor(uid);
  const action = livenessAction({
    rid,
    admittedRoom: userCurrentRoom.get(uid),
    socketId: socket.id,
    session,
    sessionSocketLive: sessionSocketLive(uid, rid),
  });
  if (action === 'ignore') return null;
  // Admitted to this room (userCurrentRoom, the same rule as mayListen), so
  // this socket belongs in it whether or not it ever sent join_room.
  socket.join(`room:${rid}`);
  if (action === 'adopt') {
    cancelPendingRelease(uid);
    joinRoomSession(uid, rid, socket.id, undefined, `adopted:${why}`);
    for (const [sn, occupant] of getSeats(rid)) if (occupant === uid) sessionSeat(uid, sn);
    console.log('[seat lease] adopted live socket', { uid, rid, sid: socket.id, why });
  }
  const seats = getSeats(rid);
  const wasHeld = [...seats.leases.values()].some(l => l.userId === uid && l.status === 'held');
  seats.renew(uid, sessionFor(uid)!.id);
  if (wasHeld || action === 'adopt') {
    void publishGuard.sync(rid);
    emitRoomState(io, rid).catch(console.error);
  }
  return action;
}

// ── Room state across a restart ────────────────────────────────────────────
// See roomStateSnapshot.ts. A restart is a dropped socket for every phone at
// once, so it gets the same rule as one: the seat is held while they come
// back. Phones that were open reconnect and re-send join_room within seconds;
// after RESTORE_SETTLE_MS anyone online but not back in the room is released,
// and anyone still offline gets the ordinary disconnect hold.
const SNAPSHOT_EVERY_MS = 10_000;
const RESTORE_SETTLE_MS = 2 * 60 * 1000;

function roomStateMaps() {
  return {
    roomSeats,
    roomLeases,
    roomMuted,
    roomLockedSeats,
    roomAdminMutedSeats,
    roomMicQueue,
    userCurrentRoom,
    hiddenInRoom,
  };
}

function saveRoomState() {
  try {
    writeSnapshotFile(buildSnapshot(roomStateMaps()));
  } catch (e) {
    console.warn('[room state] snapshot write failed:', (e as Error).message);
  }
}

function restoreRoomState(io: Server) {
  const restored = applySnapshot(takeSnapshotFile(), roomStateMaps());
  if (!restored) return;
  for (const rid of roomSeats.keys()) getSeats(rid);
  sweepSeatLeases(io);
  for (const uid of restored.users) {
    const rid = userCurrentRoom.get(uid);
    if (rid && [...getSeats(rid).values()].includes(uid)) holdForReconnect(io, uid);
  }
  console.log('[room state] restored', { users: restored.users.length, seats: restored.seats });
  const settle = setTimeout(() => {
    let released = 0;
    let held = 0;
    for (const uid of restored.users) {
      if (pendingRoomRelease.has(uid)) continue; // already handled by a disconnect
      const rid = userCurrentRoom.get(uid);
      if (rid == null) continue; // left, or moved through join_room
      if (roomSocketUserIds(rid).has(uid)) continue; // back in the room
      if (isUserOnline(uid)) {
        releaseUserFromRooms(io, uid);
        released++;
      } else {
        holdForReconnect(io, uid);
        held++;
      }
    }
    console.log('[room state] settled', { released, held });
  }, RESTORE_SETTLE_MS);
  settle.unref?.();
}

let roomStatePersistenceStarted = false;
function startRoomStatePersistence(io: Server) {
  if (roomStatePersistenceStarted) return;
  roomStatePersistenceStarted = true;
  restoreRoomState(io);
  setInterval(() => sweepSeatLeases(io), 15_000).unref?.();
  setInterval(saveRoomState, SNAPSHOT_EVERY_MS).unref?.();
  // pm2 reload sends SIGINT. A listener replaces Node's default exit, so exit
  // here once the state is on disk.
  for (const sig of ['SIGINT', 'SIGTERM'] as const) {
    process.once(sig, () => {
      saveRoomState();
      console.log(`[room state] saved on ${sig}`);
      process.exit(0);
    });
  }
}

/** Is the user back inside the room we're still holding for them? */
async function hasLiveRoomSocket(io: Server, uid: number): Promise<boolean> {
  const rid = userCurrentRoom.get(uid);
  if (!rid) return false;
  const sockets = await io.in(`room:${rid}`).fetchSockets();
  return sockets.some((s) => Number((s.data as any)?.userId) === uid);
}

/**
 * Release a user from every room they still hold state in: voice, mic queue
 * and seats. Runs when the grace window expires without them reconnecting.
 */
/**
 * Take a user out of every room's voice mesh and tell each room, so the other
 * phones close their connection to him. Seats and room membership are NOT
 * touched — that is [releaseUserFromRooms], after the grace window.
 */
function dropUserFromVoice(io: Server, uid: number) {
  for (const [rid, set] of voiceUsers.entries()) {
    if (set.delete(uid)) {
      if (!isHiddenInRoom(uid, rid)) {
        io.to(`room:${rid}`).emit('user_left_voice', { userId: uid, roomId: rid });
        emitVoiceUsers(io, rid).catch(console.error);
      }
    }
  }
}

function releaseUserFromRooms(io: Server, uid: number, reason: LeaveReason = 'leave') {
  cancelPendingRelease(uid);
  endRoomSession(uid, reason);
  const lastRoom = userCurrentRoom.get(uid) ?? null;
  for (const approvals of micApprovals.values()) approvals.delete(uid);
  userCurrentRoom.delete(uid); // #25/#31: no longer in any room
  const notifiedRooms = new Set<number>();

  // voice cleanup
  dropUserFromVoice(io, uid);

  // remove from all queues
  roomMicQueue.forEach((q, rid) => {
    if (q.includes(uid)) {
      const nq = q.filter((id) => id !== uid);
      roomMicQueue.set(rid, nq);
      void emitMicQueue(io, rid);
    }
  });

  // remove from all seats
  roomSeats.forEach((seats, rid) => {
    let changed = false;
    for (const [num, occupant] of seats.entries()) {
      if (occupant === uid) {
        seats.delete(num);
        roomMuted.get(rid)?.delete(uid);
        if (!isHiddenInRoom(uid, rid)) {
          io.to(`room:${rid}`).emit('seat_released', { seatNumber: num, userId: uid });
          io.to(`room:${rid}`).emit('user_left', { userId: uid, roomId: rid });
        }
        notifiedRooms.add(rid);
        changed = true;
      }
    }
    if (changed) {
      // Dropping off the mic — by leaving or by losing the connection — closes
      // the airtime stint. Safe to call when none is open.
      endBroadcast(uid).catch(() => {});
      emitRoomState(io, rid).catch(console.error);
      cleanupRoomStateIfEmpty(rid);
    }
  });

  // A listener (no seat) still has to disappear from the room's member list —
  // unless nobody ever saw them arrive (hidden entry).
  if (lastRoom) {
    const wasHidden = hiddenInRoom.get(lastRoom)?.delete(uid) ?? false;
    deferredVoice.delete(`${lastRoom}:${uid}`);
    closeEntryLog(uid, lastRoom);
    if (!notifiedRooms.has(lastRoom)) {
      if (!wasHidden) io.to(`room:${lastRoom}`).emit('user_left', { userId: uid, roomId: lastRoom });
      cleanupRoomStateIfEmpty(lastRoom);
    }
  }

  // They really are gone now — a rejoin is a fresh entrance again.
  for (const key of recentRoomEntries.keys()) {
    if (key.endsWith(`:${uid}`)) recentRoomEntries.delete(key);
  }

  // Dropped connection emptying the room stops the music too.
  if (lastRoom) clearMusicIfRoomEmpty(io, lastRoom).catch(() => {});

  console.log('[room release]', { uid, lastRoom });
}

let _io: Server | null = null;

/** REST callers (no socket in hand) use this after changing a room's maxSeats. */
export function applyMaxSeatsLive(rid: number, newMax: number): void {
  if (_io) applyMaxSeats(_io, rid, newMax);
}

export function emitToUser(userId: number, event: string, payload: unknown): void {
  _io?.to(`user:${userId}`).emit(event, payload);
}

/**
 * One emit to a room and some users (each socket receives it once even when it
 * is in several of the targets). Used by SPEC52 events (cp_activated, …).
 */
export function emitToRoomAndUsers(roomId: number | null, userIds: number[], event: string, payload: unknown): void {
  if (!_io) return;
  const targets = new Set<string>();
  if (roomId != null) targets.add(`room:${roomId}`);
  for (const u of userIds) {
    targets.add(`user:${u}`);
    targets.add(String(u));
  }
  if (targets.size) _io.to([...targets]).emit(event, payload);
}

/** Everyone connected (global announcements: rocket launched, …). */
export function emitGlobal(event: string, payload: unknown): void {
  _io?.emit(event, payload);
}

export function invalidateAdminCacheAndRefresh(roomId: number) {
  adminCacheTTL.delete(roomId);
  if (_io) emitRoomState(_io, roomId).catch(console.error);
}

export function broadcastRoomClosed(roomId: number) {
  if (!_io) return;
  _io.to(`room:${roomId}`).emit('room_closed', { roomId });
  for (const [uid, rid] of userCurrentRoom) if (rid === roomId) evictRoomUser(roomId, uid, 'room_closed');
}

export function evictRoomUser(rid: number, uid: number, reason: LeaveReason) {
  if (!_io || userCurrentRoom.get(uid) !== rid) return;
  releaseUserFromRooms(_io, uid, reason);
  _io.in(`user:${uid}`).socketsLeave(`room:${rid}`);
}

export const initializeSocketHandlers = (io: Server) => {
  _io = io;
  observeRoomGifts(io);
  sessionStartup = reconcileRoomSessions().catch(e => console.warn('[room session restart]', e));
  setGameBroadcastEmitter((event, payload) => io.emit(event, payload));
  // SPEC52 #39 — committed game wins → the player's room strip.
  void import('./gameWinFeed.service').then((m) =>
    m.startGameWinFeed((rid, win) => io.to(`room:${rid}`).emit('game_win', win), (uid) => userCurrentRoom.get(uid) ?? null, (win) => io.emit('game_win_broadcast', win)),
  );
  startRoomStatePersistence(io);
  startPublishGuardSweep();
  io.use(async (socket: AuthenticatedSocket, next) => {
  let payload: { userId: number };
  try {
    let token = socket.handshake.auth?.token
      || socket.handshake.headers?.authorization?.replace('Bearer ', '');

    if (!token) return next(new Error('no token'));

    // ✅ Strip surrounding quotes if stored badly
    token = token.trim().replace(/^["']|["']$/g, '');

    if (!token) return next(new Error('no token'));

    payload = verifyAccessToken(token);
  } catch (err) {
    // An expired or malformed token is routine (the app reopened after 24h
    // and refreshes on the rejection); it does not deserve a stack trace. It
    // was producing hundreds of ten-line traces a day in error.log, burying
    // the errors that matter.
    const e = err as { name?: string; message?: string; expiredAt?: unknown };
    if (e?.name === 'TokenExpiredError' || e?.name === 'JsonWebTokenError') {
      console.warn('[socket auth] rejected:', e.name, e.message ?? '', e.expiredAt ?? '');
    } else {
      console.error('[socket auth error]', err);
    }
    return next(new Error('invalid token'));
  }

  // A banned account must not hold a socket either — otherwise they stay in
  // rooms, chat and send gifts for as long as the connection lives.
  const ban = await getBanState(payload.userId);
  if (ban.banned) return next(new Error('banned'));

  socket.userId = payload.userId;
  // Mirrored onto `data` because fetchSockets() hands back RemoteSockets,
  // which carry `data` but not custom properties — buildRoomUsers needs it.
  socket.data.userId = payload.userId;
  return next();
});

  io.on('connection', (socket: AuthenticatedSocket) => {

 const uid = socket.userId;

if (uid) {
  socket.join(uid.toString());        // keep (used by WebRTC & approveMic in your code)
  socket.join(`user:${uid}`);         // ✅ ADD THIS (for dm_* events)
  console.log('[socket connected]', { uid, sid: socket.id });

  // Presence: announce only on the offline -> online transition.
  if (markOnline(uid, socket.id)) {
    io.emit('presence:update', { userId: uid, online: true });
  }
  // Send the current online roster to the freshly-connected client.
  socket.emit('presence:snapshot', { online: getOnlineUserIds() });
}

// Client can request the online roster at any time (e.g. opening a list).
socket.on('get_online_users', () => {
  socket.emit('presence:snapshot', { online: getOnlineUserIds() });
});

// Same idea, scoped to one room: who is in here right now. Lets a client
// refresh its member list on demand (opening the invite sheet, reconnecting)
// without waiting for the next join.
socket.on('get_room_users', async ({ roomId }: any) => {
  const rid = toInt(roomId);
  if (!rid) return;
  try {
    socket.emit('room_users', { roomId: rid, users: await buildRoomUsers(io, rid, socket.userId), membersCount: visibleRoomCount(rid) });
  } catch (e) {
    console.warn('[get_room_users] failed:', e);
  }
});

// ── Skill dice table: joining only subscribes you to the live round state.
// Entering a round (and paying the entry price) goes through the REST
// endpoints so the coin movement stays atomic. ──
socket.on('dice_join_table', () => {
  socket.join(DICE_TABLE_ROOM);
  socket.emit('dice_round_state', getCurrentRoundPublic());
});

socket.on('dice_leave_table', () => {
  socket.leave(DICE_TABLE_ROOM);
});

// ── Skill wheel table: joining only subscribes you to the live round state;
// entering a round (and paying the entry price) goes through REST. ──
socket.on('wheel_join_table', () => {
  socket.join(WHEEL_TABLE_ROOM);
  socket.emit('wheel_round_state', getCurrentWheelRoundPublic());
});

socket.on('wheel_leave_table', () => {
  socket.leave(WHEEL_TABLE_ROOM);
});

// ── Crazy wheel (عجلة الحظ): subscribing is free — betting, clearing and bonus
// picks all go through REST so they stay authenticated and rate-limited.
socket.on('crazy_join_table', () => {
  socket.join(CRAZY_ROOM);
  socket.emit('crazy_state', getCrazyWheelState());
});

socket.on('crazy_leave_table', () => {
  socket.leave(CRAZY_ROOM);
});

// ── Greedy cat (القط الجشع): same deal — subscribing is free, every bet goes
// through REST so it stays authenticated and rate-limited.
socket.on('greedy_join_table', () => {
  socket.join(GREEDY_ROOM);
  socket.emit('greedy_state', getGreedyCatState());
});

socket.on('greedy_leave_table', () => {
  socket.leave(GREEDY_ROOM);
});

// ── Roulette (الروليت): the same — the socket only pushes the shared table.
socket.on('roulette_join_table', () => {
  socket.join(ROULETTE_ROOM);
  socket.emit('roulette_state', getRouletteState());
});

socket.on('roulette_leave_table', () => {
  socket.leave(ROULETTE_ROOM);
});

// ── CarWheel (عجلة السيارات): the same — the socket only pushes the shared table.
socket.on('carwheel_join_table', () => {
  socket.join(CAR_WHEEL_ROOM);
  socket.emit('carwheel_state', getCarWheelState());
});

socket.on('carwheel_leave_table', () => {
  socket.leave(CAR_WHEEL_ROOM);
});

// ── Crash (طيّار): subscribing to the table is free — betting, cashing out and
// chatting all go through the REST endpoints so they stay authenticated and
// rate-limited. The socket only pushes state.
socket.on('crash_join_table', () => {
  socket.join(CRASH_ROOM);
  socket.emit('crash_state', getCrashStatePublic());
  socket.emit('crash_chat_history', getCrashChat(50));
});

socket.on('crash_leave_table', () => {
  socket.leave(CRASH_ROOM);
});

// ── Lion & tiger arena: same deal — subscribing to the ring is free, entering
// a round (and paying the ticket price) goes through the REST endpoints. ──
socket.on('boxing_join_table', () => {
  socket.join(BOXING_RING_ROOM);
  socket.emit('boxing_round_state', getCurrentBoxingRoundPublic());
});

socket.on('boxing_leave_table', () => {
  socket.leave(BOXING_RING_ROOM);
});

// Step 5: voice quality check. A speaker reports their mic self-test result
// (live audio track + echo/noise/gain processing on). Broadcast so every
// client can show a "perfect mic" badge on that seat.
socket.on('mic_status', ({ roomId, ok }: any) => {
  const rid = toInt(roomId);
  const uid = socket.userId;
  if (!uid || !rid) return;
  io.to(`room:${rid}`).emit('mic_verified', { userId: uid, ok: !!ok });
});

socket.on('send_dm', async ({ toUserId, text }: any) => {
  try {
  const senderId = socket.userId;
  const receiverId = Number(toUserId);
  const clean = (text ?? '').toString().trim();
  if (!senderId || !receiverId || !clean) return;

  // القائمة السوداء — a block in either direction stops the DM.
  if (await isBlockedBetween(senderId, receiverId)) {
    socket.emit('dm_blocked', {
      toUserId: receiverId,
      message: 'لا يمكن إرسال رسالة — يوجد حظر بينكما',
    });
    return;
  }

  // قفل الرسائل الخاصة — same gate as POST /messages/send.
  const access = await checkDmAccess(senderId, receiverId);
  if (!access.allowed) {
    socket.emit('dm_blocked', {
      toUserId: receiverId,
      code: access.code,
      message: access.message,
      priceCoins: access.priceCoins,
    });
    return;
  }

  const userAId = Math.min(senderId, receiverId);
  const userBId = Math.max(senderId, receiverId);

  const conv = await prisma.conversation.upsert({
    where: { userAId_userBId: { userAId, userBId } },
    create: {
      userAId,
      userBId,
      participants: { create: [{ userId: senderId }, { userId: receiverId }] },
    },
    update: {},
  });

  const msg = await prisma.$transaction(async (tx) => {
  const m = await tx.directMessage.create({
    data: { conversationId: conv.id, senderId, text: clean, type: 'text' },
    include: { sender: { select: {
  id: true,
  name: true,
  avatarUrl: true,        // 🔥 ADD THIS
  avatarFrameUrl: true,
  level: true,
} } },
  });

  await tx.conversation.update({
    where: { id: conv.id },
    data: { lastMessageId: m.id, lastMessageAt: m.createdAt },
  });

  return m;
});

  const dmPayload = {
    id: msg.id,
    conversationId: msg.conversationId,
    senderId: msg.senderId,
    text: msg.text,
    imageUrl: msg.imageUrl,
    type: msg.type,
    createdAt: msg.createdAt.toISOString(),
    sender: msg.sender,
  };

  // ✅ emit to both users
  io.to(`user:${senderId}`).emit('dm_new_message', dmPayload);
  io.to(`user:${receiverId}`).emit('dm_new_message', dmPayload);

  // optional: update conversation list live (simple payload)
  io.to(`user:${senderId}`).emit('dm_conversation_updated', {
    conversationId: conv.id,
    partnerId: receiverId,
    lastMessage: clean,
    lastMessageTime: msg.createdAt.toISOString(),
  });

  io.to(`user:${receiverId}`).emit('dm_conversation_updated', {
    conversationId: conv.id,
    partnerId: senderId,
    lastMessage: clean,
    lastMessageTime: msg.createdAt.toISOString(),
  });
  } catch (err) {
    console.error('[socket.send_dm] handler error:', err);
    socket.emit('error', { event: 'send_dm', message: 'Internal error' });
  }
});

socket.on('set_seat_count', async ({ roomId, seatCount }: any) => {
  try {
  const rid = toInt(roomId);
  const count = toInt(seatCount);
  const uid = socket.userId;
  if (rid === null || count === null || !uid) return; // ✅ correct

  await populateAdmins(rid);
  if (!getAdmins(rid).has(uid)) return;

  const safe = Math.max(MIN_ROOM_SEATS, Math.min(MAX_ROOM_SEATS, count)); // ✅ no ! needed
  await prisma.room.update({ where: { id: rid }, data: { maxSeats: safe } });
  applyMaxSeats(io, rid, safe);
  } catch (err) {
    console.error('[socket.set_seat_count] handler error:', err);
    socket.emit('error', { event: 'set_seat_count', message: 'Internal error' });
  }
});

// ============================================================
// ROOM MUSIC CONTROLS — owner / room admin only
// ============================================================
// Every handler ends in a `room_music_state` broadcast, so the control bar and
// the audio of every listener are driven by exactly one payload shape.

/** Start (or restart) the queue. `tracks` is the controller's playlist. */
socket.on('music_play', async ({ roomId, tracks, index, positionMs }: any) => {
  try {
    const rid = toInt(roomId);
    const uid = socket.userId;
    if (!rid || !uid) return;
    if (!(await canControlMusic(rid, uid))) {
      socket.emit('music_denied', { roomId: rid, message: 'تشغيل الموسيقى متاح لصاحب الغرفة والمشرفين فقط' });
      return;
    }

    const incoming = sanitizeTracks(tracks);
    const existing = roomMusic.get(rid);
    const queue = incoming.length > 0 ? incoming : existing?.tracks ?? [];
    if (queue.length === 0) return;

    const rawIndex = Number(index);
    const requested = Number.isFinite(rawIndex) ? Math.trunc(rawIndex) : existing?.index ?? 0;
    const safeIndex = Math.min(Math.max(0, requested), queue.length - 1);
    const startAt = Math.max(0, Number(positionMs) || 0);

    const user = await prisma.user.findUnique({ where: { id: uid }, select: { name: true } });

    roomMusic.set(rid, {
      hostId: uid,
      hostName: user?.name ?? 'مستخدم',
      tracks: queue,
      index: safeIndex,
      isPlaying: true,
      positionMs: startAt,
      updatedAt: Date.now(),
    });

    broadcastMusic(io, rid);
  } catch (err) {
    console.error('[socket.music_play] handler error:', err);
  }
});

socket.on('music_pause', async ({ roomId }: any) => {
  try {
    const rid = toInt(roomId);
    const uid = socket.userId;
    if (!rid || !uid) return;
    const st = roomMusic.get(rid);
    if (!st) return;
    if (!(await canControlMusic(rid, uid))) return;

    settleMusicPosition(st);
    st.isPlaying = false;
    broadcastMusic(io, rid);
  } catch (err) {
    console.error('[socket.music_pause] handler error:', err);
  }
});

socket.on('music_resume', async ({ roomId }: any) => {
  try {
    const rid = toInt(roomId);
    const uid = socket.userId;
    if (!rid || !uid) return;
    const st = roomMusic.get(rid);
    if (!st) return;
    if (!(await canControlMusic(rid, uid))) return;

    st.isPlaying = true;
    st.updatedAt = Date.now();
    broadcastMusic(io, rid);
  } catch (err) {
    console.error('[socket.music_resume] handler error:', err);
  }
});

/** ⏭ / ⏪ — the queue wraps in both directions, so it never dead-ends. */
async function stepMusic(rid: number, uid: number, delta: number) {
  const st = roomMusic.get(rid);
  if (!st || st.tracks.length === 0) return;
  if (!(await canControlMusic(rid, uid))) return;

  const n = st.tracks.length;
  st.index = ((st.index + delta) % n + n) % n;
  st.positionMs = 0;
  st.isPlaying = true;
  st.updatedAt = Date.now();
  broadcastMusic(io, rid);
}

// SPEC52 #20 — animated emoji over the sender's mic. Only an allow-listed
// emoji id is accepted (the app ships the light animations; nothing heavy
// travels), the seat is the server's own record of where the sender sits, and
// one emoji per 1.5 s per user. Broadcast: {emojiId, senderId, seatId, ts}.
socket.on('room_emoji_send', async ({ roomId, emojiId }: any = {}) => {
  try {
    const rid = toInt(roomId);
    const uid = socket.userId;
    const id = String(emojiId ?? '');
    // Client 31/10 — "c:<id>" is an emoji the admin uploaded from the
    // dashboard; its list may be open only to VIP or to chosen IDs.
    const customId = /^c:\d+$/.test(id) ? Number(id.slice(2)) : null;
    if (!rid || !uid || (customId == null && !ROOM_EMOJI_IDS.has(id))) return;
    const now = Date.now();
    const last = lastRoomEmojiAt.get(uid) ?? 0;
    if (now - last < 1500) return;
    const custom = customId != null ? await customEmojiForSend(uid, customId) : null;
    if (customId != null && !custom) {
      socket.emit('room_emoji_rejected', { roomId: rid, message: 'هذا الإيموجي غير متاح لك' });
      return;
    }
    let seatId: number | null = null;
    for (const [sn, occ] of roomSeats.get(rid) ?? new Map<number, number>()) {
      if (occ === uid) {
        seatId = sn;
        break;
      }
    }
    if (seatId == null) {
      socket.emit('room_emoji_rejected', { roomId: rid, message: 'اصعد على المايك لإرسال الإيموجي' });
      return;
    }
    lastRoomEmojiAt.set(uid, now);
    // Draw once on the server; never accept a result supplied by the sender.
    const outcome = custom ? {} : roomEmojiOutcome(id);
    io.to(`room:${rid}`).emit('room_emoji', {
      roomId: rid, emojiId: id, senderId: uid, seatId, ...outcome,
      ...(custom ? { imageUrl: custom.imageUrl, name: custom.name } : {}),
      timestamp: now,
    });
  } catch (err) {
    console.error('[socket.room_emoji_send] handler error:', err);
  }
});

socket.on('music_next', async ({ roomId }: any) => {
  try {
    const rid = toInt(roomId);
    const uid = socket.userId;
    if (!rid || !uid) return;
    await stepMusic(rid, uid, 1);
  } catch (err) {
    console.error('[socket.music_next] handler error:', err);
  }
});

socket.on('music_prev', async ({ roomId }: any) => {
  try {
    const rid = toInt(roomId);
    const uid = socket.userId;
    if (!rid || !uid) return;
    await stepMusic(rid, uid, -1);
  } catch (err) {
    console.error('[socket.music_prev] handler error:', err);
  }
});

// ❌ — stop everything and make the bar disappear for the whole room.
socket.on('music_stop', async ({ roomId }: any) => {
  try {
    const rid = toInt(roomId);
    const uid = socket.userId;
    if (!rid || !uid) return;
    if (!roomMusic.has(rid)) return;
    if (!(await canControlMusic(rid, uid))) return;

    roomMusic.delete(rid);
    io.to(`room:${rid}`).emit('room_music_state', { roomId: rid, active: false, serverTime: Date.now() });
  } catch (err) {
    console.error('[socket.music_stop] handler error:', err);
  }
});

/**
 * A track finished on a listener's device. Every client reports it at roughly
 * the same moment, so the first report wins and the rest are ignored — the
 * `index` guard plus the 1.5s window stops the queue from skipping several
 * songs at once.
 */
socket.on('music_ended', async ({ roomId, index }: any) => {
  try {
    const rid = toInt(roomId);
    const uid = socket.userId;
    if (!rid || !uid) return;
    const st = roomMusic.get(rid);
    if (!st) return;
    if (Number(index) !== st.index) return;
    if (Date.now() - st.updatedAt < 1500) return;

    const n = st.tracks.length;
    st.index = (st.index + 1) % n; // last song → back to the first
    st.positionMs = 0;
    st.isPlaying = true;
    st.updatedAt = Date.now();
    broadcastMusic(io, rid);
  } catch (err) {
    console.error('[socket.music_ended] handler error:', err);
  }
});

/** Client-side resync (app resumed, socket reconnected). */
socket.on('music_sync', ({ roomId }: any) => {
  const rid = toInt(roomId);
  if (!rid) return;
  socket.emit('room_music_state', buildMusicPayload(rid));
});

socket.on('moveSeat', async ({ roomId, fromSeat, toSeat }: any) => {
  const rid = toInt(roomId);
  const from = toInt(fromSeat);
  const to = toInt(toSeat);
  const uid = socket.userId;
  if (!rid || !uid) return;
  const reject = (message: string) => {
    socket.emit('seat_error', { roomId: rid, seatNumber: to ?? 0, code: 'MOVE_FAILED', message });
    emitRoomState(io, rid, socket).catch(console.error);
  };
  try {
    if (!from || !to) return reject('رقم المايك غير صالح');
    if (!socket.rooms.has(`room:${rid}`)) return reject('أنت لست داخل الغرفة');

    const room = await prisma.room.findUnique({ where: { id: rid }, select: { maxSeats: true } });
    const maxSeats = room?.maxSeats ?? 8;

    // Same self-heal as take_seat: a seat above the room's mic count is dead.
    const seats = getSeats(rid);
    for (const [sn, occ] of seatsAboveMax(seats.entries(), maxSeats)) {
      if (occ === uid) releaseSeat(io, rid, sn, uid, 'seat_count_reduced');
    }

    // Validate EVERYTHING before touching state.
    const why = moveRejection({ seats, locked: getLockedSeats(rid), uid, from, to, maxSeats });
    if (why) return reject(why);

    const lease = seats.leases.get(from);
    seats.delete(from);
    seats.set(to, uid);
    markMuteChanged(rid, uid);
    if (lease) seats.leases.set(to, { ...lease }); // keep lease semantics for the moved seat
    // getMuted() is keyed by user, so the mute state follows them untouched.

    try { await publishGuard.syncWithin(rid); } catch (e) { console.error('[socket.moveSeat] publish sync failed:', e); }

    io.to(`room:${rid}`).emit('seat_moved', { roomId: rid, from, to, userId: uid });
    await emitRoomState(io, rid);
    // Second snapshot shortly after, for clients that missed the first.
    setTimeout(() => { emitRoomState(io, rid).catch(console.error); }, 1500);
  } catch (err) {
    console.error('[socket.moveSeat] handler error:', err);
    reject('تعذّر نقل المايك، حاول مرة أخرى');
  }
});



// Room owner/admin settings; platform mic-only privileges do not grant these.
for (const event of ['room_set_chat_lock', 'room_chat_block', 'room_set_mic_request_mode']) {
  socket.on(event, async (payload: any = {}) => {
    try {
      const rid = toInt(payload.roomId);
      const uid = socket.userId;
      if (!rid || !uid) return;
      await populateAdmins(rid);
      if (!getAdmins(rid).has(uid)) return;
      if (event === 'room_chat_block') {
        const targetId = toInt(payload.userId);
        if (!targetId || typeof payload.blocked !== 'boolean') return;
        if (payload.blocked) {
          await (prisma as any).roomChatBlock.upsert({
            where: { roomId_userId: { roomId: rid, userId: targetId } },
            create: { roomId: rid, userId: targetId, byUserId: uid }, update: { byUserId: uid },
          });
        } else await (prisma as any).roomChatBlock.deleteMany({ where: { roomId: rid, userId: targetId } });
      } else {
        const value = event === 'room_set_chat_lock' ? payload.locked : payload.required;
        if (typeof value !== 'boolean') return;
        const data = event === 'room_set_chat_lock' ? { chatLocked: value } : { micRequestRequired: value };
        await (prisma as any).room.update({ where: { id: rid }, data });
      }
      io.to(`room:${rid}`).emit('room_settings_updated', await roomSettings(rid));
    } catch (e) {
      console.warn('[room settings]', e);
      socket.emit('error', { event, message: 'تعذر تحديث إعدادات الغرفة' });
    }
  });
}

socket.on('seat_lock', async ({ roomId, seatNumber, locked }: any) => {
  const rid = toInt(roomId);
  const sn = toInt(seatNumber);
  const uid = socket.userId;
  if (!rid || !sn || !uid) return;

  await populateAdmins(rid);
  const admins = getAdmins(rid);
  if (!(await canControlMic(roomId, uid))) return; // room admin/owner, or platform admin (A18)

  const room = await prisma.room.findUnique({
    where: { id: rid },
    select: { maxSeats: true },
  });
  const maxSeats = room?.maxSeats ?? 8;
  if (sn < 1 || sn > maxSeats) return;

  const set = getLockedSeats(rid);
  const willLock = locked === true || locked?.toString() === 'true';

  if (willLock) set.add(sn);
  else set.delete(sn);

  // ✅ broadcast to everyone
  io.to(`room:${rid}`).emit('seat_lock', {
    roomId: rid,
    seatNumber: sn,
    locked: willLock,
  });

  // ✅ strong sync: snapshot refresh
  await emitRoomState(io, rid);
});

// Admin mutes/unmutes a seat position — broadcast so all clients reflect it.
socket.on('seat_mute_lock', async ({ roomId, seatNumber, muted }: any) => {
  const rid = toInt(roomId);
  const sn = toInt(seatNumber);
  const uid = socket.userId;
  if (!rid || !sn || !uid) return;
  await populateAdmins(rid);
  if (!getAdmins(rid).has(uid)) return; // only admin/owner
  const willMute = muted === true || muted?.toString() === 'true';
  const mutedSet = getAdminMutedSeats(rid);
  if (willMute) mutedSet.add(sn); else mutedSet.delete(sn);
  io.to(`room:${rid}`).emit('seat_mute_lock', {
    roomId: rid,
    seatNumber: sn,
    muted: willMute,
  });
});

socket.on('take_seat', async ({ roomId, seatNumber }: any) => {
  try {
  const rid = toInt(roomId);
  const sn = toInt(seatNumber);
  const uid = socket.userId;
  if (!rid || !sn || !uid) return;
  // Only someone the room admitted can sit on its mics.
  if (!(await mayListen(uid, rid)) || isHiddenInRoom(uid, rid)) return;
  await populateAdmins(rid);
  const settings = await roomSettings(rid);
  if (settings.micRequestRequired && !getAdmins(rid).has(uid) && !micApprovals.get(rid)?.has(uid)) {
    socket.emit('seat_error', { roomId: rid, seatNumber: sn, code: 'MIC_REQUEST_REQUIRED', message: 'اطلب المايك أولاً' });
    return;
  }

  // make sure socket is in the room so it receives updates too
  socket.join(`room:${rid}`);

  const lockedSet = getLockedSeats(rid);
if (lockedSet.has(sn)) {
  socket.emit('seat_error', {
    roomId: rid,
    seatNumber: sn,
    message: 'Seat is locked',
  });
  return;
}

  // Per-user seat block (admin moderation): cannot take any seat until cleared.
  const seatBlock = await prisma.roomMember
    .findUnique({
      where: { userId_roomId: { userId: uid, roomId: rid } },
      select: { seatBlocked: true },
    })
    .catch(() => null);
  if (seatBlock?.seatBlocked) {
    socket.emit('seat_error', {
      roomId: rid,
      seatNumber: sn,
      message: 'تم منعك من الجلوس على المايك بواسطة الإدارة',
    });
    return;
  }

  const seats = getSeats(rid);
const room = await prisma.room.findUnique({
  where: { id: rid },
  select: { maxSeats: true },
});
const maxSeats = room?.maxSeats ?? 8;

if (sn < 1 || sn > maxSeats) {
  socket.emit('seat_error', { roomId: rid, seatNumber: sn, message: 'Invalid seat number' });
  return;
}

  // seat occupied?
  if (seats.has(sn)) {
socket.emit('seat_error', {
  roomId: rid,
  seatNumber: sn,
  message: 'Seat already occupied',
});
    return;
  }

  // Self-heal: a seat above the (reduced) mic count no longer exists, so the
  // user is not really seated there.
  for (const [num, occupant] of seatsAboveMax(seats.entries(), maxSeats)) {
    if (occupant === uid) releaseSeat(io, rid, num, uid, 'seat_count_reduced');
  }

  // user already seated somewhere?
  for (const [num, occupant] of seats.entries()) {
    if (occupant === uid) {
socket.emit('seat_error', {
  roomId: rid,
  seatNumber: sn,
  message: 'You are already seated',
});
      return;
    }
  }

  const approved = micApprovals.get(rid)?.delete(uid) ?? false;
  seats.set(sn, uid);

// Persist seat to DB — composite PK @@id([userId, roomId])
try {
  await prisma.roomMember.upsert({
    where: { userId_roomId: { userId: uid, roomId: rid } },
    create: { roomId: rid, userId: uid, role: 'member' },
    update: { joinedAt: new Date() },
  });
} catch (err) {
  console.error('[socket.take_seat] roomMember upsert failed:', err);
  seats.delete(sn); // roll back in-memory seat
  if (approved) grantMicApproval(rid, uid);
  socket.emit('seat_error', { roomId: rid, seatNumber: sn, message: 'Failed to claim seat, please try again' });
  return;
}

  setMuted(rid, uid, true); // start muted
  // The SFU must let them publish before the phone hears about the seat.
  await publishGuard.syncWithin(rid);

  // Airtime starts the moment the seat is held (owner request: أيام وساعات
  // البث). Fire-and-forget — never let bookkeeping fail a seat claim.
  startBroadcast(uid, rid).catch(() => {});

  const u = await prisma.user.findUnique({
    where: { id: uid },
    select: {
  id: true,
  name: true,
  avatarUrl: true,        // 🔥 ADD THIS
  avatarFrameUrl: true,
  // `meta` = the frame's inner-hole guides from لوحة التحكم, so the
  // client can seat the avatar exactly inside the ring whatever the
  // artwork's padding or decoration is (client: "دائرة الاطار من الداخل
  // على حرف المايك والصورة ايا كان حجمه وايا كانت زخرفته").
  activeFrame: { select: { assetUrl: true, meta: true } },
  level: true,
  displayId: true,
  vipLevel: true,
}
  });
      const avatarFrameUrl = u?.activeFrame?.assetUrl ?? u?.avatarFrameUrl ?? null;

      console.log("🧪 BACKEND seat_occupied:", {
  seatNumber: sn,
  userId: uid,
  username: u?.name,
  avatarFrameUrl,
});

  // ✅ broadcast to everyone (this is what other devices need)
  io.to(`room:${rid}`).emit('seat_occupied', {
    seatNumber: sn,
    userId: uid,
    username: u?.name ?? null,
    avatarUrl: u?.avatarUrl ?? null,
    avatarFrameUrl, // ✅ ADD THIS
    frameImageUrl: avatarFrameUrl,
    frameMeta: (u?.activeFrame as any)?.meta ?? null,
    level: u?.level ?? 1,
    displayId: u?.displayId ?? null,
    vipLevel: u?.vipLevel ?? 0,
    nameColor: nameColorSync(u?.vipLevel),
    isMuted: true,
  });

  console.log("DEBUG USER:", u);
  // optional: if you use voice list as “on mic”, don’t add here until unmuted
  // getVoiceSet(rid).add(uid);
  // await emitVoiceUsers(io, rid);

  // optional full snapshot (strongest sync)
  await emitRoomState(io, rid);
  } catch (err) {
    console.error('[socket.take_seat] handler error:', err);
    socket.emit('error', { event: 'take_seat', message: 'Internal error' });
  }
});

// ----------------------------
// Snapshot request (Flutter calls this)
// ----------------------------
socket.on('init_room_seats', async ({ roomId }: any) => {
  const rid = toInt(roomId);
  if (!rid) return;
  if (!socket.userId || !(await mayListen(socket.userId, rid))) return;

  // make sure socket is in the room so it receives updates
  socket.join(`room:${rid}`);

  // Snapshot requests are private, including hidden entrants.
  await emitRoomState(io, rid, socket);
});

    // ----------------------------
    // Join room (chat/seats)
    // ----------------------------
    socket.on('join_room', async ({ roomId, code, hiddenBypass, reconnectCount, lastDisconnectReason, seatLeaseVersion, shareToken }: any) => {
      try {
      const uid = socket.userId;
      const rid = toInt(roomId);
      if (!uid || !rid) return;

      const roomRow = await prisma.room.findUnique({
        where: { id: rid },
        select: { isLocked: true, accessCode: true, ownerId: true, isActive: true, allowHiddenEntry: true },
      });
      if (!roomRow?.isActive) {
        socket.emit('join_denied', { roomId: rid, reason: 'closed' });
        return;
      }
      // Already admitted and just re-syncing after a reconnect: the gate was
      // passed on the way in, so do not ask for the password again.
      const alreadyInside = userCurrentRoom.get(uid) === rid;
      const hiddenOn = await isFeatureOn(uid, 'HIDDEN_MODE').catch(() => false);

      // ── Locked-room gate (2026-09-26): a locked room with a PIN admits ONLY
      // its owner without the PIN. Room admins, supervisors and platform super
      // admins no longer bypass it — an exceptional entry needs one of two
      // explicit, server-checked grants:
      //   • HIDDEN_MODE holders who answered "نعم" to "الغرفة مغلقة، هل تريد
      //     الدخول بدون كلمة مرور؟" (the app sends hiddenBypass: true), when
      //     the room allows it;
      //   • the ROOM_LOCK_BYPASS permission from «منح المميزات».
      // Every such entry is logged. (isLocked with no PIN is a legacy boolean
      // lock and stays open, so nobody is locked out for good.) ──
      let lockBypass: string | null = null;
      if (roomRow.isLocked && roomRow.accessCode && !alreadyInside) {
        const provided = code != null ? String(code).trim() : '';
        const canHidden = hiddenOn && roomRow.allowHiddenEntry;
        if (roomRow.ownerId === uid) {
          lockBypass = 'OWNER';
        } else if (provided && provided === roomRow.accessCode) {
          lockBypass = null;
        } else if (hiddenBypass === true && canHidden) {
          lockBypass = 'HIDDEN_MODE';
        } else if (await hasFeature(uid, 'ROOM_LOCK_BYPASS').catch(() => false)) {
          lockBypass = 'ROOM_LOCK_BYPASS';
        } else {
          socket.emit('join_denied', {
            roomId: rid,
            reason: 'locked',
            // Lets a new app offer the hidden-entry question instead of the
            // PIN box. The server decides again when the answer comes back.
            canHiddenBypass: canHidden,
            wrongCode: provided.length > 0,
          });
          socket.leave(`room:${rid}`);
          return;
        }
      }

      // ── Ban/kick gate: an active (non-expired) RoomBan blocks entry. ──
      const ban = await prisma.roomBan
        .findUnique({
          where: { roomId_userId: { roomId: rid, userId: uid } },
          select: { expiresAt: true, reason: true },
        });
      if (ban && (!ban.expiresAt || ban.expiresAt > new Date())) {
        console.log('[join_denied]', { uid, rid, reason: 'banned', until: ban.expiresAt });
        socket.emit('join_denied', {
          roomId: rid,
          reason: 'banned',
          until: ban.expiresAt ?? null,
          message: ban.reason ?? 'تم طردك من هذه الغرفة',
        });
        socket.leave(`room:${rid}`);
        return;
      }

      await sessionStartup;
      const invitedBy = await shareInviter(shareToken, rid);
      if (!socket.connected) return;
      sweepSeatLeases(io);
      const locked = getLockedSeats(rid);

      // Already counted as being in this room → this join is a re-sync after a
      // reconnect/foreground, not a new entrance.
      const isResync = userCurrentRoom.get(uid) === rid;

      // One room at a time: entering this one LEAVES the previous one, seat and
      // all. Without this the seat, the mic queue slot and the voice membership
      // of the old room all survived — the user showed up on the mic in a room
      // they were no longer looking at, and their voice was still routed there.
      // The app leaves the old room itself now; this is the guarantee that holds
      // for every client, including ones that never will.
      const previousRoom = userCurrentRoom.get(uid);
      if (previousRoom && previousRoom !== rid) {
        console.log('[join_room] leaving previous room first', { uid, previousRoom, rid });
        await performLeaveRoom(io, socket, uid, previousRoom, 'switch_room');
      }

      // Hidden entry: decided once per entrance (a re-sync keeps whatever the
      // entrance decided) and marked BEFORE the socket joins the room — a
      // roster request landing in between must already leave them out.
      const hiddenEntry = alreadyInside ? isHiddenInRoom(uid, rid) : hiddenOn;
      if (!alreadyInside) {
        if (hiddenEntry) getHiddenSet(rid).add(uid);
        else hiddenInRoom.get(rid)?.delete(uid);
      }

      // A room the dashboard took off the home list returns when its owner
      // opens it again. (Imported lazily: roomRanking imports this module.)
      if (roomRow.ownerId === uid && !hiddenEntry) {
        void import('./roomRanking.service')
          .then((m) => m.unhideRoom(rid))
          .then((was) => { if (was) console.log('[room hidden] owner reopened', { rid, uid }); })
          .catch(() => {});
      }

      cancelPendingRelease(uid); // back in time — keep whatever they still hold
      socket.join(`room:${rid}`);
      userCurrentRoom.set(uid, rid); // #25/#31: track actual current room
      socket.data.seatLeaseVersion = seatLeaseVersion === 1 ? 1 : 0;
      const session = joinRoomSession(uid, rid, socket.id, reconnectCount, lastDisconnectReason);
      getSeats(rid).renew(uid, session.id);
      for (const [sn, occupant] of getSeats(rid)) if (occupant === uid) sessionSeat(uid, sn);
      await populateAdmins(rid);

      // Their voice join was held back until the gate let them in: complete it.
      if (deferredVoice.delete(`${rid}:${uid}`)) {
        getVoiceSet(rid).add(uid);
        if (!hiddenEntry) await emitVoiceUsers(io, rid);
      }

      if (!alreadyInside) {
        if (invitedBy != null || hiddenEntry || (lockBypass && lockBypass !== 'OWNER')) {
          await openEntryLog(uid, rid, hiddenEntry, lockBypass, invitedBy);
        }
      }

      const admins = getAdmins(rid);
      const seatsMap = getSeats(rid);
      const mutedMap = getMuted(rid);
      const queue = getQueue(rid);

      console.log('[join_room]', {
        uid,
        rid,
        admins: Array.from(admins),
        seats: Array.from(seatsMap.entries()),
        queue,
      });

      // ── Group 12: entrance announcement for EVERY user (user_joined below
      // only fires for auto-seated admins). Carries the user's active entrance
      // banner design (bought in store or granted via VIP) + level/VIP for the
      // animated banner and the "[Name] دخل الغرفة" chat line. Debounced so
      // reconnects don't spam the room. ──
      const entryKey = `${rid}:${uid}`;
      const lastEntry = recentRoomEntries.get(entryKey) ?? 0;
      // `isResync`: they never left (grace window / still-open session), so the
      // room must not see them "enter" again, however long they were away.
      if (!isResync && !hiddenEntry && Date.now() - lastEntry > ENTRANCE_DEBOUNCE_MS) {
        recentRoomEntries.set(entryKey, Date.now());
        try {
          const [entrant, activeBanner, activeEffect, entrantBadges] = await Promise.all([
            prisma.user.findUnique({
              where: { id: uid },
              select: { name: true, avatarUrl: true, displayId: true, level: true, vipLevel: true },
            }),
            (prisma as any).userItem.findFirst({
              where: { userId: uid, isActive: true, item: { type: 'ENTRANCE_BANNER' } },
              // `meta` carries the dashboard-set inner box + 9-slice guides so
              // the client can lay the text inside the bar's EMPTY area
              // whatever the artwork's decoration looks like.
              include: { item: { select: { assetUrl: true, meta: true } } },
            }),
            (prisma as any).userItem.findFirst({
              where: { userId: uid, isActive: true, item: { type: 'ENTRANCE_EFFECT' } },
              include: { item: { select: { assetUrl: true } } },
            }),
            userBadgeIcons(uid),
          ]);
          io.to(`room:${rid}`).emit('user_entered', {
            roomId: rid,
            userId: uid,
            username: entrant?.name ?? (entrant?.displayId ? `#${entrant.displayId}` : 'مستخدم'),
            avatarUrl: entrant?.avatarUrl ?? null,
            displayId: entrant?.displayId ?? null,
            level: entrant?.level ?? 1,
            vipLevel: entrant?.vipLevel ?? 0,
            nameColor: nameColorSync(entrant?.vipLevel),
            bannerUrl: activeBanner?.item?.assetUrl ?? null,
            bannerMeta: activeBanner?.item?.meta ?? null,
            // The entrance line reads "فهد VIP 6 · LV 8 دخل الغرفة" and shows
            // his badges, so it carries them.
            badges: entrantBadges,
          });

          // The entrance video/sound used to be played locally by the entrant
          // only, so nobody else in the room ever saw or heard it. Broadcast it
          // to the whole room (entrant included) from this single event so every
          // client starts it at the same moment.
          const effectUrl = activeEffect?.item?.assetUrl ?? null;
          console.log('[entrance]', {
            uid,
            rid,
            effect: effectUrl ? 'yes' : 'none',
            // How many sockets actually receive it — if this is 1 while two
            // devices are in the room, the problem is room membership, not the
            // effect itself.
            recipients: io.sockets.adapter.rooms.get(`room:${rid}`)?.size ?? 0,
          });
          if (effectUrl) {
            io.to(`room:${rid}`).emit('seat_effect', {
              roomId: rid,
              userId: uid,
              video: effectUrl,
              kind: 'entrance',
            });
          }
        } catch (e) {
          console.warn('[join_room] user_entered emit failed:', e);
        }
      }

      // A9 — NO auto-seating, for anyone.
      //
      // This used to seat every member of `admins` (room owner + room
      // moderators + EVERY platform super admin) on the first free mic the
      // moment they joined. The owner asked for it gone outright, so a super
      // admin can sit in a room and watch without announcing himself:
      // "الغاء الصعود التلقائي تماما - اللي عايز يصعد يضغط مايك عشان السوبر
      // ادمن يقدر يتابع متخفي". Taking a seat is a deliberate tap now, and the
      // normal take-seat path already handles admins correctly.

      // Unified snapshot (full seats 1..maxSeats) to avoid payload mismatches.
      await emitRoomState(io, rid, hiddenEntry ? socket : undefined);

      // Roster, both directions:
      //  • `user_joined` for EVERY entrant — it used to fire only inside the
      //    auto-seat-admin branch, so an ordinary user entering never appeared
      //    in anyone else's member list.
      //  • `room_users` back to the joiner, who otherwise has no way to learn
      //    about the people already in the room.
      // Together these are what makes "دعوة إلى المقعد" list the whole room
      // instead of just the viewer.
      try {
        const joiner = await prisma.user.findUnique({
          where: { id: uid },
          select: { id: true, name: true, avatarUrl: true, displayId: true, level: true, vipLevel: true },
        });
        const joinedPayload = {
          userId: uid,
          roomId: rid,
          username: joiner?.name ?? (joiner?.displayId ? `#${joiner.displayId}` : 'مستخدم'),
          avatarUrl: joiner?.avatarUrl ?? null,
          displayId: joiner?.displayId ?? null,
          level: joiner?.level ?? 1,
          vipLevel: joiner?.vipLevel ?? 0,
          nameColor: nameColorSync(joiner?.vipLevel),
        };
        // A hidden entrant is told about himself only.
        if (hiddenEntry) socket.emit('user_joined', joinedPayload);
        else io.to(`room:${rid}`).emit('user_joined', joinedPayload);
        socket.emit('room_users', { roomId: rid, users: await buildRoomUsers(io, rid, uid), membersCount: visibleRoomCount(rid) });
        socket.emit('room_entry_mode', { roomId: rid, hidden: hiddenEntry, lockBypass });
      } catch (e) {
        console.warn('[join_room] roster emit failed:', e);
      }

      void emitMicQueue(io, rid, socket);

      // Music already playing? Hand the newcomer the current track AND its
      // position so they join mid-song instead of starting it over.
      socket.emit('room_music_state', buildMusicPayload(rid));
      } catch (err) {
        console.error('[socket.join_room] handler error:', err);
        socket.emit('error', { event: 'join_room', message: 'Internal error' });
      }
    });

    // ----------------------------
    // Leave room
    // ----------------------------
/**
 * Everything that has to happen when a user stops being in a room: the socket
 * leaves it, the seat and the mic queue are freed, voice is torn down and the
 * room is told.
 *
 * Extracted from the `leave_room` handler because `join_room` needs exactly the
 * same work for the room the user is coming FROM. Nothing used to do that, so
 * entering a second room left the first one holding the seat: the client
 * reported "لما ادخل اي غرفه بفضل معلق علي المايك في الغرفه اللي قبلها", and
 * the room he had left went on showing him on the mic. Enforced here rather
 * than only in the app, so an old build cannot leave a stale seat behind.
 */
async function performLeaveRoom(
  io: Server,
  socket: AuthenticatedSocket,
  uid: number,
  rid: number,
  reason: LeaveReason = 'leave',
) {
  if (userCurrentRoom.get(uid) !== rid) return;
  cancelPendingRelease(uid);
  micApprovals.get(rid)?.delete(uid);
  endRoomSession(uid, reason);
  socket.leave(`room:${rid}`);
  if (userCurrentRoom.get(uid) === rid) userCurrentRoom.delete(uid); // #25/#31
  // A deliberate exit ends the debounce window: coming back in is a real
  // entrance and must play for the whole room, however fast they return.
  // Reconnects never send leave_room, so they stay debounced.
  recentRoomEntries.delete(`${rid}:${uid}`);
  const wasHidden = hiddenInRoom.get(rid)?.delete(uid) ?? false;
  deferredVoice.delete(`${rid}:${uid}`);
  closeEntryLog(uid, rid);
  console.log('[leave_room]', { uid, rid, hidden: wasHidden });

  // Voice membership is NOT tied to a seat: every member joins voice, listeners
  // included (the room is joined listen-only and upgraded on taking a seat).
  // This used to be dropped only inside the seat loop below, so anyone who left
  // without a seat stayed in the room's voice set for the life of the process —
  // and every remaining client kept trying to hold a peer connection open to
  // someone who was gone.
  if (getVoiceSet(rid).delete(uid)) {
    if (!wasHidden) io.to(`room:${rid}`).emit('user_left_voice', { userId: uid, roomId: rid });
    if (!wasHidden) await emitVoiceUsers(io, rid);
  }

  // cleanup: remove from queue
  const q = getQueue(rid).filter((id) => id !== uid);
  roomMicQueue.set(rid, q);

  // cleanup: remove from seats
  const seats = getSeats(rid);
  for (const [num, occupant] of seats.entries()) {
    if (occupant === uid) {
      seats.delete(num);
      getMuted(rid).delete(uid);
      endBroadcast(uid).catch(() => {}); // left the room while on the mic

      io.to(`room:${rid}`).emit('seat_released', { seatNumber: num, userId: uid });

      getVoiceSet(rid).delete(uid);
      emitVoiceUsers(io, rid);
    }
  }

  // ✅ ONE strong snapshot after all cleanup
  if (!wasHidden) await emitRoomState(io, rid);
  cleanupRoomStateIfEmpty(rid);

  if (!wasHidden) void emitMicQueue(io, rid);

  if (!wasHidden) {
    io.to(`room:${rid}`).emit('user_left', {
      userId: uid,
      roomId: rid,
    });
  }

  // Last one out turns the music off.
  await clearMusicIfRoomEmpty(io, rid);
}

socket.on('leave_room', async ({ roomId }: any) => {
  const rid = toInt(roomId);
  const uid = socket.userId;
  if (!uid || !rid) return;
  await performLeaveRoom(io, socket, uid, rid);
});


    // ----------------------------
    // Chat
    // ----------------------------
    socket.on('send_message', async ({ roomId, message, imageUrl }: any) => {
      try {
      const uid = socket.userId;
      const rid = toInt(roomId);
      // ✅ FIX: limit message length to prevent DB/client abuse
      const MAX_MSG = 500;
      const clean = (message?.toString().trim().slice(0, MAX_MSG) ?? '') as string;

      // صور في شات الروم — the picture was uploaded through /upload/image
      // first; only OUR uploads are accepted as a url, and the sender must
      // clear the VIP bar set in لوحة التحكم (room_image_min_vip).
      let picture: string | null = null;
      if (imageUrl != null && String(imageUrl).trim()) {
        const raw = String(imageUrl).trim();
        const ours = /^(https?:\/\/[^/]+)?\/uploads\/[A-Za-z0-9._-]+$/.test(raw);
        if (!ours) {
          socket.emit('room_message_rejected', { code: 'BAD_IMAGE', message: 'صورة غير صالحة' });
          return;
        }
        const { pictureDenial } = await import('../controllers/messages.controller');
        const denial = uid ? await pictureDenial(uid, 'room') : null;
        if (denial) {
          socket.emit('room_message_rejected', denial);
          return;
        }
        // Stored and sent absolute, like every other upload url the app gets.
        picture = raw.startsWith('/')
          ? `${(process.env.PUBLIC_BASE_URL ?? process.env.BASE_URL ?? '').replace(/\/+$/, '')}${raw}`
          : raw;
      }
      if (!uid || !rid || (!clean && !picture)) return;
      if (!isUserInRoom(uid, rid) || !socket.rooms.has(`room:${rid}`)) return;
      await populateAdmins(rid);
      const settings = await roomSettings(rid);
      const rejection = chatRejection(settings, uid, getAdmins(rid).has(uid));
      if (rejection) { socket.emit('room_message_rejected', rejection); return; }


      // ✅ FIX: fetch username from DB — never trust client-provided username (was spoofable)
      const user = await prisma.user.findUnique({
        where: { id: uid },
        // A20 — displayId included: the profile card opened from a chat
        // message had no source for it and printed the INTERNAL row id, which
        // is not the number anyone can search, report or block by.
        select: { name: true, avatarUrl: true, level: true, vipLevel: true, displayId: true },
      });
      const username = user?.name ?? 'Unknown';

      // Group 12: the sender's active chat-bubble design (store/dashboard-managed).
      let bubbleUrl: string | null = null;
      // Dashboard-set inner box + 9-slice guides for that bubble design, so the
      // text lands inside the empty middle instead of over the decoration.
      let bubbleMeta: any = null;
      try {
        const activeBubble = await (prisma as any).userItem.findFirst({
          where: { userId: uid, isActive: true, item: { type: 'CHAT_BUBBLE' } },
          include: { item: { select: { assetUrl: true, meta: true } } },
        });
        bubbleUrl = activeBubble?.item?.assetUrl ?? null;
        bubbleMeta = activeBubble?.item?.meta ?? null;
      } catch (e) {
        console.warn('[send_message] bubble lookup failed:', e);
      }

      // The شارات shown under the writer's name in the bubble.
      const badges = await userBadgeIcons(uid);

      const msg = await prisma.roomMessage.create({
        data: {
          roomId: rid,
          userId: uid,
          username,
          content: clean,
          type: picture ? 'image' : 'text',
          imageUrl: picture,
          timestamp: new Date(),
        },
      });

      io.to(`room:${rid}`).emit('new_message', {
        id: msg.id,
        roomId: rid,
        userId: uid,
        username,
        message: clean,
        type: picture ? 'image' : 'text',
        imageUrl: picture,
        timestamp: Date.now(),
        avatar: user?.avatarUrl ?? null,
        // Group 12: level-tiered + custom chat bubbles.
        level: user?.level ?? 1,
        vipLevel: user?.vipLevel ?? 0,
        nameColor: nameColorSync(user?.vipLevel),
        displayId: user?.displayId ?? null,
        bubbleUrl,
        bubbleMeta,
        // Identity line above the text: "فهد  VIP 6 · LV 8" + his badges.
        badges,
      });
      } catch (err) {
        console.error('[socket.send_message] handler error:', err);
        socket.emit('error', { event: 'send_message', message: 'Internal error' });
      }
    });

    // ----------------------------
    // من المتحدث الآن؟
    // Each client measures its OWN microphone level and reports transitions;
    // the server just fans them out so every seat can draw the pulsing ring.
    // Deliberately not persisted and not validated against the seat map —
    // it is transient presentation state, and a client that lies about it can
    // only make its own ring flicker.
    // ----------------------------
    socket.on('speaking', ({ roomId, isSpeaking }: any) => {
      const rid = toInt(roomId);
      const uid = socket.userId;
      if (!rid || !uid || isHiddenInRoom(uid, rid)) return;
      socket.to(`room:${rid}`).emit('user_speaking', {
        roomId: rid,
        userId: uid,
        isSpeaking: isSpeaking === true,
      });
    });

    socket.on('typing', ({ roomId, username, isTyping }: any) => {
      const rid = toInt(roomId);
      if (!rid || !socket.userId || isHiddenInRoom(socket.userId, rid)) return;
      io.to(`room:${rid}`).emit('typing', {
        userId: socket.userId,
        username,
        isTyping,
      });
    });

    // ----------------------------
    // Mic queue
    // ----------------------------
    socket.on('request_mic', ({ roomId }: any) => {
      const rid = toInt(roomId);
      const uid = socket.userId;
      if (!uid || !rid || !isUserInRoom(uid, rid) || isHiddenInRoom(uid, rid)) return;

      console.log('[request_mic]', { uid, rid });

      const q = getQueue(rid);
      if (!q.includes(uid)) q.push(uid);
      void emitMicQueue(io, rid);
    });

    socket.on('cancel_mic_request', ({ roomId }: any) => {
      const rid = toInt(roomId);
      const uid = socket.userId;
      if (!uid || !rid) return;

      console.log('[cancel_mic_request]', { uid, rid });

      const q = getQueue(rid).filter((id) => id !== uid);
      roomMicQueue.set(rid, q);
      void emitMicQueue(io, rid);
    });

    socket.on('approve_mic', async ({ roomId, targetUserId, userId }: any) => {
  try {
  const adminId = socket.userId;
  const rid = toInt(roomId);
  const targetId = toInt(targetUserId ?? userId);

  if (!adminId || !rid || !targetId) return;

  let adminsSet = getAdmins(rid);
  if (adminsSet.size === 0) {
    await populateAdmins(rid);
    adminsSet = getAdmins(rid);
  }

  if (!adminsSet.has(adminId)) {
    console.log('❌ approve_mic rejected: not admin', { adminId, rid });
    return;
  }

  if (!getQueue(rid).includes(targetId) || !roomSocketUserIds(rid).has(targetId) || !isUserInRoom(targetId, rid) || isHiddenInRoom(targetId, rid)) return;
  grantMicApproval(rid, targetId);
  // remove from queue
  const q = getQueue(rid).filter((id) => id !== targetId);
  roomMicQueue.set(rid, q);

  const room = await prisma.room.findUnique({
    where: { id: rid },
    select: { maxSeats: true },
  });
  const maxSeatsRaw = room?.maxSeats ?? 8;
  const maxSeats = maxSeatsRaw > 0 ? maxSeatsRaw : 8;

  const seats = getSeats(rid);
  const lockedSet = getLockedSeats(rid);

  let seatNum: number | null = null;

  // already seated?
  for (const [num, occupant] of seats.entries()) {
    if (occupant === targetId) {
      seatNum = num;
      break;
    }
  }

  // find free + NOT locked
  if (seatNum == null) {
    for (let i = 1; i <= maxSeats; i++) {
      if (!seats.has(i) && !lockedSet.has(i)) {
        seatNum = i;
        break;
      }
    }
  }

  if (seatNum == null) {
    console.log('[approve_mic] no seat available', { rid, targetId });
    void emitMicQueue(io, rid);
    return;
  }

  micApprovals.get(rid)?.delete(targetId);
  seats.set(seatNum, targetId);
  setMuted(rid, targetId, false);
  await publishGuard.syncWithin(rid);

  const u = await prisma.user.findUnique({
    where: { id: targetId },
    // ✅ FIX: also join activeFrame — was missing so approved users showed no frame
    // unlike take_seat and join_room which both do this correctly
    select: {
      id: true,
      name: true,
      avatarUrl: true,
      avatarFrameUrl: true,
      // `meta` = the frame's inner-hole guides from لوحة التحكم, so the
  // client can seat the avatar exactly inside the ring whatever the
  // artwork's padding or decoration is (client: "دائرة الاطار من الداخل
  // على حرف المايك والصورة ايا كان حجمه وايا كانت زخرفته").
  activeFrame: { select: { assetUrl: true, meta: true } },
      level: true,
    },
  });

  // ✅ FIX: prefer activeFrame.assetUrl (same priority as take_seat)
  const avatarFrameUrl = u?.activeFrame?.assetUrl ?? u?.avatarFrameUrl ?? null;

  io.to(`room:${rid}`).emit('seat_occupied', {
  seatNumber: seatNum,
  userId: targetId,
  username: u?.name ?? null,
  avatarUrl: u?.avatarUrl ?? null,
  avatarFrameUrl, // ✅ ADD THIS
  level: u?.level ?? 1,
  isMuted: false,
});

  void emitMicQueue(io, rid);

  // voice list
  getVoiceSet(rid).add(targetId);
  await emitVoiceUsers(io, rid);

  // notify user directly
  io.to(targetId.toString()).emit('approve_mic', { roomId: rid, userId: targetId });

  // strong sync snapshot
  await emitRoomState(io, rid);
  } catch (err) {
    console.error('[socket.approve_mic] handler error:', err);
    socket.emit('error', { event: 'approve_mic', message: 'Internal error' });
  }
});

// #12: admin/supervisor invites a specific audience user onto a SPECIFIC seat
// (unlike approve_mic which auto-picks). Works even if the seat is closed/muted.
socket.on('invite_to_seat', async ({ roomId, targetUserId, seatNumber }: any) => {
  try {
    const adminId = socket.userId;
    const rid = toInt(roomId);
    const targetId = toInt(targetUserId);
    const seatNum = toInt(seatNumber);
    if (!adminId || !rid || !targetId || !seatNum) return;

    let adminsSet = getAdmins(rid);
    if (adminsSet.size === 0) { await populateAdmins(rid); adminsSet = getAdmins(rid); }
    if (!adminsSet.has(adminId)) return; // owner + supervisor/admins only

    const room = await prisma.room.findUnique({ where: { id: rid }, select: { maxSeats: true } });
    const maxSeats = (room?.maxSeats ?? 8) > 0 ? (room?.maxSeats ?? 8) : 8;
    if (seatNum < 1 || seatNum > maxSeats) return;

    const seats = getSeats(rid);
    if (seats.has(seatNum) && seats.get(seatNum) !== targetId) {
      socket.emit('seat_error', { message: 'Seat occupied' });
      return;
    }

    // Do NOT seat the user here. Send an invitation they can accept or refuse;
    // `seat_invite_response` below does the actual seating on acceptance.
    purgeExpiredSeatInvites();
    const inviter = await prisma.user.findUnique({
      where: { id: adminId },
      select: { name: true, displayId: true },
    });
    const fromUsername = inviter?.name ?? (inviter?.displayId ? `#${inviter.displayId}` : 'مشرف');

    const inviteId = `${rid}:${seatNum}:${targetId}:${Date.now()}`;
    pendingSeatInvites.set(inviteId, {
      roomId: rid,
      seatNumber: seatNum,
      targetUserId: targetId,
      fromUserId: adminId,
      fromUsername,
      expiresAt: Date.now() + SEAT_INVITE_TTL_MS,
    });

    io.to(targetId.toString()).emit('seat_invite', {
      inviteId,
      roomId: rid,
      seatNumber: seatNum,
      fromUserId: adminId,
      fromUsername,
      expiresInMs: SEAT_INVITE_TTL_MS,
    });
    socket.emit('seat_invite_sent', { inviteId, targetUserId: targetId, seatNumber: seatNum });
  } catch (err) {
    console.error('[socket.invite_to_seat] handler error:', err);
    socket.emit('error', { event: 'invite_to_seat', message: 'Internal error' });
  }
});

/** The invitee answers a mic invitation. Seats them only on `accept: true`. */
socket.on('seat_invite_response', async ({ inviteId, accept }: any) => {
  try {
    const uid = socket.userId;
    if (!uid || !inviteId) return;

    purgeExpiredSeatInvites();
    const invite = pendingSeatInvites.get(String(inviteId));
    if (!invite) {
      socket.emit('seat_error', { message: 'انتهت صلاحية الدعوة' });
      return;
    }
    // Only the person who was invited may answer it.
    if (invite.targetUserId !== uid) return;
    pendingSeatInvites.delete(String(inviteId));

    const rid = invite.roomId;
    if (userCurrentRoom.get(uid) !== rid || !socket.rooms.has(`room:${rid}`)) return;
    const seatNum = invite.seatNumber;

    if (isHiddenInRoom(uid, rid)) return;
    await populateAdmins(rid);
    if (!getAdmins(rid).has(invite.fromUserId)) return;
    if (accept !== true) {
      io.to(invite.fromUserId.toString()).emit('seat_invite_result', {
        roomId: rid, seatNumber: seatNum, userId: uid, accepted: false,
      });
      return;
    }

    const seats = getSeats(rid);
    if (seats.has(seatNum) && seats.get(seatNum) !== uid) {
      socket.emit('seat_error', { message: 'المقعد مشغول الآن' });
      io.to(invite.fromUserId.toString()).emit('seat_invite_result', {
        roomId: rid, seatNumber: seatNum, userId: uid, accepted: false, reason: 'occupied',
      });
      return;
    }

    // remove the invitee from any current seat + the mic queue
    for (const [num, occ] of seats.entries()) if (occ === uid) seats.delete(num);
    roomMicQueue.set(rid, getQueue(rid).filter((id) => id !== uid));

    micApprovals.get(rid)?.delete(uid);
    void emitMicQueue(io, rid);
    seats.set(seatNum, uid);
    setMuted(rid, uid, false);
    await publishGuard.syncWithin(rid);

    const u = await prisma.user.findUnique({
      where: { id: uid },
      select: { id: true, name: true, avatarUrl: true, avatarFrameUrl: true, // `meta` = the frame's inner-hole guides from لوحة التحكم, so the
  // client can seat the avatar exactly inside the ring whatever the
  // artwork's padding or decoration is (client: "دائرة الاطار من الداخل
  // على حرف المايك والصورة ايا كان حجمه وايا كانت زخرفته").
  activeFrame: { select: { assetUrl: true, meta: true } }, level: true },
    });
    const avatarFrameUrl = u?.activeFrame?.assetUrl ?? u?.avatarFrameUrl ?? null;

    io.to(`room:${rid}`).emit('seat_occupied', {
      seatNumber: seatNum, userId: uid, username: u?.name ?? null,
      avatarUrl: u?.avatarUrl ?? null, avatarFrameUrl, level: u?.level ?? 1, isMuted: false,
    });
    getVoiceSet(rid).add(uid);
    await emitVoiceUsers(io, rid);
    io.to(uid.toString()).emit('approve_mic', { roomId: rid, userId: uid });
    io.to(invite.fromUserId.toString()).emit('seat_invite_result', {
      roomId: rid, seatNumber: seatNum, userId: uid, accepted: true, username: u?.name ?? null,
    });
    await emitRoomState(io, rid);
  } catch (err) {
    console.error('[socket.seat_invite_response] handler error:', err);
    socket.emit('error', { event: 'seat_invite_response', message: 'Internal error' });
  }
});


    socket.on('reject_mic', async ({ roomId, targetUserId, userId }: any) => {
      const adminId = socket.userId;
      const rid = toInt(roomId);
      const targetId = toInt(targetUserId ?? userId);
      if (!adminId || !rid || !targetId) return;

      let adminsSet = getAdmins(rid);
      if (adminsSet.size === 0) {
        await populateAdmins(rid);
        adminsSet = getAdmins(rid);
      }
      if (!adminsSet.has(adminId)) return;

      micApprovals.get(rid)?.delete(targetId);
      const q = getQueue(rid).filter((id) => id !== targetId);
      roomMicQueue.set(rid, q);
      void emitMicQueue(io, rid);
    });

    socket.on('set_seat_mute', async ({ roomId, seatNumber, targetUserId, mute }) => {
    const rid = toInt(roomId);
    const sn = toInt(seatNumber);
    const target = toInt(targetUserId);
    if (!rid || !sn || !target || socket.userId == null) return;

    await populateAdmins(rid);
    const admins = getAdmins(rid);
    if (!(await canControlMic(roomId, socket.userId))) return; // + platform admin (A18)

    // verify target is actually on that seat
    const seats = getSeats(rid);
    if (seats.get(sn) !== target) return;

setMuted(rid, target, !!mute); // ✅ target = userId


    io.to(`room:${rid}`).emit('seat_mute_changed', {
      roomId: rid,
      seatNumber: sn,
      userId: target,
      isMuted: !!mute,
    });
    await emitRoomState(io, rid);
  });

socket.on('remove_from_seat', async ({ roomId, seatNumber, targetUserId }) => {
  const rid = toInt(roomId);
  const sn = toInt(seatNumber);
  const target = toInt(targetUserId);
  if (!rid || !sn || !target || socket.userId == null) return;

  await populateAdmins(rid);
  const admins = getAdmins(rid);
  if (!admins.has(socket.userId)) return;

  // Platform staff are immune on the seat path too, not just over REST:
  // a super admin may only be pulled down by another super admin, and an
  // admin only by an admin or above. Ranked so the room owner can never
  // touch either of them.
  try {
    const roles = await (prisma as any).user.findMany({
      where: { id: { in: [target, socket.userId] } },
      select: { id: true, isSuperAdmin: true, isAdmin: true },
    });
    const tier = (id: number) => {
      const r = roles.find((x: any) => x.id === id);
      return r?.isSuperAdmin ? 2 : r?.isAdmin ? 1 : 0;
    };
    if (tier(target) > 0 && tier(socket.userId) < tier(target)) return;
  } catch (e) {
    console.warn('remove_from_seat staff check failed:', e);
  }

  const seats = getSeats(rid);
  if (seats.get(sn) !== target) return;

  seats.delete(sn);
  getMuted(rid).delete(target); // ✅ FIX
  endBroadcast(target).catch(() => {}); // pulled off the mic → airtime stops

  io.to(`room:${rid}`).emit('seat_released', {
    roomId: rid,
    seatNumber: sn,
    userId: target,
  });

  await emitRoomState(io, rid);
});

    // ----------------------------
    // Seat controls
    // ----------------------------
    socket.on('leave_seat', async ({ roomId, seatNumber, seatId }: any) => {
      try {
        const rid = toInt(roomId);
        const seatNum = toInt(seatNumber ?? seatId);
        const uid = socket.userId;
        if (!uid || !rid || !seatNum) return;

        const seats = getSeats(rid);
        const occupiedUserId = seats.get(seatNum);

        if (occupiedUserId == null) {
          return socket.emit('error', { message: 'Seat not found' });
        }
        if (occupiedUserId !== uid) {
          return socket.emit('error', { message: 'Not your seat' });
        }

        releaseSeat(io, rid, seatNum, uid, 'leave');

        socket.emit('left_seat', { seatId: seatNum, seatNumber: seatNum, roomId: rid });

        await emitVoiceUsers(io, rid);
        await emitRoomState(io, rid);
      } catch (err) {
        console.error('leave_seat error:', err);
        socket.emit('error', { message: 'Could not leave seat' });
      }
    });

    socket.on('toggle_mute', async ({ roomId, seatNumber, isMuted }: any = {}, ack?: any) => {
      // Old clients send no ack callback; every reply must tolerate that.
      const reply = (r: { ok: boolean; muted?: boolean; message?: string }) => {
        if (typeof ack === 'function') { try { ack(r); } catch { /* ignore */ } }
      };
      try {
        const rid = toInt(roomId);
        const uid = socket.userId;
        if (!uid || !rid) return reply({ ok: false, message: 'بيانات غير صالحة' });

        const seats = getSeats(rid);
        // The client's seat number can be stale (seat just moved): use the
        // seat this user really holds instead of dropping the request.
        let seatNum = toInt(seatNumber);
        if (!seatNum || seats.get(seatNum) !== uid) {
          seatNum = null;
          for (const [num, occ] of seats.entries()) if (occ === uid) { seatNum = num; break; }
        }
        if (!seatNum) return reply({ ok: false, message: 'أنت لست على مايك' });

        // Force-mute: an admin muted this user — block self-unmute, keep muted.
        if (!isMuted) {
          const fm = await prisma.roomMember
            .findUnique({
              where: { userId_roomId: { userId: uid, roomId: rid } },
              select: { forceMuted: true },
            })
            .catch(() => null);
          if (fm?.forceMuted) {
            setMuted(rid, uid, true);
            socket.emit('seat_mute_changed', {
              roomId: rid,
              seatNumber: seatNum,
              userId: uid,
              isMuted: true,
              forced: true,
            });
            return reply({ ok: false, message: 'تم كتم صوتك بواسطة الإدارة' });
          }
        }

        setMuted(rid, uid, !!isMuted);

        console.log('[toggle_mute]', { uid, rid, seatNum, isMuted: !!isMuted });

        io.to(`room:${rid}`).emit('seat_mute_changed', {
          roomId: rid,
          seatNumber: seatNum,
          userId: uid,
          isMuted: !!isMuted,
        });
        reply({ ok: true, muted: !!isMuted });

        if (!!isMuted) {
          getVoiceSet(rid).delete(uid);
        } else {
          getVoiceSet(rid).add(uid);
        }
        await emitVoiceUsers(io, rid);
        await emitRoomState(io, rid);
      } catch (err) {
        console.error('[socket.toggle_mute] handler error:', err);
        reply({ ok: false, message: 'تعذّر تغيير حالة المايك' });
      }
    });





    // ----------------------------
    // Voice presence (ONE SET ONLY)
    // ----------------------------
    socket.on('user_joined_voice', async ({ roomId, resume }: any) => {
      const rid = Number(roomId);
      // ✅ FIX: always use socket.userId — never trust client-provided userId (was IDOR)
      const uid = socket.userId;
      if (!rid || !uid) return;

      // Only someone the room let in joins its voice.
      if (!(await mayListen(uid, rid))) {
        console.log('🚫 user_joined_voice deferred (not admitted yet)', { rid, uid });
        deferredVoice.add(`${rid}:${uid}`);
        return;
      }

      // ✅ ensure membership in room to broadcast reliably (race safe)
      socket.join(`room:${rid}`);
      // Signalling is relayed only between users placed in the same room
      // (voiceRelayTarget). A phone that re-announced voice without a
      // join_room — e.g. after a server restart emptied these maps while its
      // room screen sat in the PiP bubble — is placed here.
      if (!userCurrentRoom.has(uid)) userCurrentRoom.set(uid, rid);

      console.log('🎤 user_joined_voice', { rid, uid });

      // `resume: true` = re-announce after a reconnect. The room kept them in
      // the voice set (we no longer drop people on a dead socket), so every
      // peer still holds a dead RTCPeerConnection for them and would skip
      // re-creating it. Tell the room to tear that peer down first, then
      // re-add — otherwise the returning user comes back mute.
      const voice = getVoiceSet(rid);
      if (resume === true && voice.has(uid) && !isHiddenInRoom(uid, rid)) {
        socket.to(`room:${rid}`).emit('user_left_voice', { userId: uid, roomId: rid });
      }

      voice.add(uid);
      if (!isHiddenInRoom(uid, rid)) await emitVoiceUsers(io, rid);
    });

    
    socket.on('get_voice_users', ({ roomId }: any) => {
      const rid = Number(roomId);
      if (!rid) return;

      const snapshot = voiceSnapshot(rid);
      console.log('👥 voice_users', { rid, users: snapshot.users, speakers: snapshot.speakers });

      socket.emit('voice_users', snapshot);
    });

    socket.on('user_left_voice', async ({ roomId, userId }: any) => {
      const rid = Number(roomId);
      const uid = Number(userId ?? socket.userId);
      if (!rid || !uid) return;

      console.log('🎤 user_left_voice', { rid, uid });

      getVoiceSet(rid).delete(uid);
      if (!isHiddenInRoom(uid, rid)) await emitVoiceUsers(io, rid);

    });

    // ----------------------------
    // WebRTC signaling (direct by userId room)
    // ----------------------------
socket.on('webrtc_offer', ({ to, offer, roomId }: any) => {
  const target = voiceRelayTarget(socket.userId, to, roomId);
  if (!target) return;
  // No per-message log: in a mesh room these fire hundreds of times a minute
  // (every candidate of every pair), which filled the pm2 logs and cost the
  // event loop time the voice signalling needs.
  io.to(target).emit('webrtc_offer', { from: socket.userId, offer, roomId: toInt(roomId) });
});

socket.on('webrtc_answer', ({ to, answer, roomId }: any) => {
  const target = voiceRelayTarget(socket.userId, to, roomId);
  if (!target) return;
  io.to(target).emit('webrtc_answer', { from: socket.userId, answer, roomId: toInt(roomId) });
});

socket.on('webrtc_ice_candidate', ({ to, candidate, roomId }: any) => {
  const target = voiceRelayTarget(socket.userId, to, roomId);
  if (!target) return;
  io.to(target).emit('webrtc_ice_candidate', { from: socket.userId, candidate, roomId: toInt(roomId) });
});


    // Installed clients predate application heartbeats. Engine.IO pong is their
    // liveness fallback; new clients must send the explicit room heartbeat.
    socket.conn.on('packet', (packet: { type: string }) => {
      if (packet.type !== 'pong' || socket.data.seatLeaseVersion === 1) return;
      const uid = socket.userId;
      const rid = uid ? userCurrentRoom.get(uid) : undefined;
      // A pong names no room: only a socket already inside the admitted room
      // counts (a home-screen socket of the same user must not).
      if (!uid || !rid || !socket.rooms.has(`room:${rid}`)) return;
      if (!applyLiveness(io, socket, uid, rid, 'pong')) return;
      sessionHeartbeat(uid, socket.id, undefined);
    });

    socket.on('seat_heartbeat', async (payload: any = {}) => {
      const uid = socket.userId;
      const rid = toInt(payload?.roomId);
      if (!uid || !rid) return;
      sweepSeatLeases(io);
      // Any live socket of a user admitted to this room proves he is here,
      // whether or not it re-sent join_room (see livenessAction).
      if (!applyLiveness(io, socket, uid, rid, 'heartbeat')) return;
      // It sends seat_heartbeat, so it is a lease-v1 client even when it never
      // sent the join_room that would have said so.
      socket.data.seatLeaseVersion = 1;
      const seats = getSeats(rid);
      sessionHeartbeat(uid, socket.id, payload.voiceState);

      // Reconcile the mic icon with what the phone says (weak network can drop
      // toggle_mute). Only on a real change, never against admin/force mutes,
      // never right after a server-side mute change, and never if the mute
      // state changed while we awaited the DB.
      if (typeof payload?.micMuted === 'boolean') {
        try {
          let seatNum: number | null = null;
          for (const [num, occ] of seats.entries()) if (occ === uid) { seatNum = num; break; }
          const before = seatNum != null ? getMuted(rid).get(uid) : undefined;
          const changedAtBefore = muteChangedAt(rid, uid);
          if (seatNum != null
              && shouldReconcileMute({
                micMuted: payload.micMuted,
                seated: true,
                adminMuted: getAdminMutedSeats(rid).has(seatNum),
                forceMuted: false,
                current: before,
                voiceState: payload.voiceState,
                msSinceServerChange: changedAtBefore == null ? undefined : Date.now() - changedAtBefore,
              })) {
            const fm = payload.micMuted
              ? null
              : await prisma.roomMember
                  .findUnique({
                    where: { userId_roomId: { userId: uid, roomId: rid } },
                    select: { forceMuted: true },
                  })
                  .catch(() => ({ forceMuted: true })); // DB hiccup: fail closed, never unmute
            // Re-read after the await: the seat or mute may have changed meanwhile.
            const stillSeated = seats.get(seatNum) === uid;
            const cur = stillSeated ? getMuted(rid).get(uid) : undefined;
            const changedDuringAwait = cur !== before || muteChangedAt(rid, uid) !== changedAtBefore;
            if (!changedDuringAwait && shouldReconcileMute({
              micMuted: payload.micMuted,
              seated: stillSeated,
              adminMuted: getAdminMutedSeats(rid).has(seatNum),
              forceMuted: !!fm?.forceMuted,
              current: cur,
              voiceState: payload.voiceState,
              msSinceServerChange: undefined,
            })) {
              setMuted(rid, uid, payload.micMuted);
              if (payload.micMuted) getVoiceSet(rid).delete(uid); else getVoiceSet(rid).add(uid);
              io.to(`room:${rid}`).emit('seat_mute_changed', {
                roomId: rid,
                seatNumber: seatNum,
                userId: uid,
                isMuted: payload.micMuted,
              });
              await emitVoiceUsers(io, rid);
              await emitRoomState(io, rid);
            }
          }
        } catch (err) {
          console.error('[socket.seat_heartbeat] mute reconcile error:', err);
        }
      }
    });

    // ----------------------------
    // Disconnect cleanup (ONE ONLY)
    // ----------------------------
    socket.on('disconnect', (reason) => {
      const uid = socket.userId;
      if (!uid) return;

      const rid = userCurrentRoom.get(uid);
      if (rid && !isHiddenInRoom(uid, rid) && !roomSocketUserIds(rid).has(uid)) {
        io.to(`room:${rid}`).emit('user_left', { roomId: rid, userId: uid });
        void emitVoiceUsers(io, rid);
        void buildRoomUsers(io, rid).then(users => io.to(`room:${rid}`).emit('room_users', { roomId: rid, users, membersCount: visibleRoomCount(rid) })).catch(console.error);
      }
      if (sessionDisconnected(uid, socket.id, String(reason))) {
        // The socket that owned the session died, but a newer one of the same
        // user is already back inside the room (a token-refresh rebuild
        // connects the new socket before the old one's disconnect lands):
        // that is not a lost connection, so move the session instead of
        // flagging the seat "held".
        const other = rid ? liveRoomSocketOf(uid, rid, socket.id) : undefined;
        if (rid && other) applyLiveness(io, other, uid, rid, 'disconnect');
        else holdForReconnect(io, uid);
      }
      // Another device/tab of the same user is still connected → nothing to
      // tear down, they're demonstrably still here.
      if (!markOffline(uid, socket.id)) {
        console.log('[disconnect] (other sockets still live)', { uid });
        return;
      }

      // Presence: announce only when the user's last socket goes away.
      io.emit('presence:update', { userId: uid, online: false });

      // Voice: out NOW, not after the grace window. A dead socket cannot
      // signal, so every other phone in the room was left retrying a
      // connection to a "ghost" for up to 12 hours (ROOM_DISCONNECT_GRACE_MS)
      // — the silent seat and the churn behind "المايك بيقع". The seat is still
      // held below; on reconnect the app re-announces with user_joined_voice
      // (resume) and rejoins the mesh, having already torn its own peers down.
      dropUserFromVoice(io, uid);

      // Seat / room membership are NOT released here — a screen lock or an
      // app switch kills the socket, and the user must stay in the room as if
      // they never moved. Hold everything for the grace window; if they come
      // back (reconnect), the timer is cancelled and nobody in the room ever
      // saw them leave.
      console.log('[disconnect]', { uid, graceMs: DISCONNECT_GRACE_MS });
      holdForReconnect(io, uid);
    });
  });

  
};
