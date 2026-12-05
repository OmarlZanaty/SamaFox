const configuredLeaseMs = Number(process.env.ROOM_SEAT_LEASE_MS);
export const SEAT_LEASE_MS = Number.isFinite(configuredLeaseMs) && configuredLeaseMs > 0
  ? configuredLeaseMs : 12 * 60 * 60 * 1000;
export const SEAT_STALE_MS = 45_000;
export interface SeatLease {
  userId: number;
  sessionId: string;
  status: 'occupied' | 'held';
  lastHeartbeat: number;
  leaseExpiresAt: number;
}

/** Seat ownership remains in the room map; this metadata has the same lifetime. */
export class LeasedSeats extends Map<number, number> {
  readonly leases = new Map<number, SeatLease>();
  constructor(private session: (uid: number) => string, private changed: (uid: number, seat: number | null) => void = () => {}) {
    super();
  }
  override set(seat: number, uid: number): this {
    if (this.get(seat) !== uid) {
      this.leases.set(seat, {
        userId: uid, sessionId: this.session(uid), status: 'occupied',
        lastHeartbeat: Date.now(), leaseExpiresAt: Date.now() + SEAT_LEASE_MS,
      });
    }
    super.set(seat, uid);
    this.changed(uid, seat);
    return this;
  }
  override delete(seat: number): boolean {
    const uid = this.get(seat);
    this.leases.delete(seat);
    const removed = super.delete(seat);
    if (removed && uid != null) this.changed(uid, null);
    return removed;
  }
  override clear(): void {
    for (const seat of this.keys()) this.delete(seat);
  }
  renew(uid: number, sessionId: string, now = Date.now()): boolean {
    for (const lease of this.leases.values()) {
      if (lease.userId !== uid || lease.leaseExpiresAt <= now) continue;
      lease.sessionId = sessionId;
      lease.status = 'occupied';
      lease.lastHeartbeat = now;
      lease.leaseExpiresAt = now + SEAT_LEASE_MS;
      return true;
    }
    return false;
  }
  hold(uid: number): boolean {
    const lease = [...this.leases.values()].find(l => l.userId === uid);
    if (!lease || lease.status === 'held') return false;
    lease.status = 'held';
    lease.leaseExpiresAt = lease.lastHeartbeat + SEAT_LEASE_MS;
    return true;
  }
}

/**
 * What a liveness signal (seat_heartbeat, or an engine pong for old clients)
 * from one socket does to the user's room session and seat lease.
 *
 * The lease used to be renewed ONLY by the socket the room session was bound
 * to, and only `join_room` binds it. A phone whose socket was rebuilt twice in
 * a row (the second reconnect broadcast was debounced away), a restarted
 * server (sessions live in memory, none survive), or a room kept in the PiP
 * bubble gets back into `room:<id>` through `user_joined_voice` /
 * `init_room_seats` without a `join_room`. Its heartbeats then arrived on a
 * live socket inside the room and were all dropped, so the seat went "held"
 * 45 s later and stayed held for the whole 12 h lease while the occupant sat
 * on the mic and talked (2026-12-05, room 242, users 1556/1558).
 *
 *  - renew:  the session already belongs to this socket.
 *  - adopt:  the user is admitted to this room and this socket is live, but
 *            the session is missing, elsewhere, or bound to a socket that is
 *            gone: rebind the session to this socket, then renew.
 *  - ignore: not admitted to this room, or another live socket of the same
 *            user (second device) owns the session and renews it itself.
 */
export type LivenessAction = 'renew' | 'adopt' | 'ignore';
export function livenessAction(p: {
  rid: number;
  admittedRoom: number | undefined;
  socketId: string;
  session: { socketId: string; roomId: number } | undefined;
  /** The socket the session is bound to is connected and inside room:rid. */
  sessionSocketLive: boolean;
}): LivenessAction {
  if (!p.rid || p.admittedRoom !== p.rid) return 'ignore';
  const s = p.session;
  if (s && s.roomId === p.rid && s.socketId === p.socketId) return 'renew';
  if (s && s.roomId === p.rid && p.sessionSocketLive) return 'ignore';
  return 'adopt';
}

export function seatHolders(seats: LeasedSeats): Set<number> {
  return new Set(seats.values());
}
