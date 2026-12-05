import { test, describe, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { makeDb } from './fakeDb';
import {
  CpError,
  assertNotCpLocked,
  chargeCpAcceptFee,
  computeCpLevel,
  daysSince,
  readCpSettings,
} from '../../services/cpUnlock.service';
import {
  adminLinkPair,
  adminSetCpLock,
  adminUpdatePair,
  getUserCpOverview,
  updateCpPolicy,
} from '../../services/cpAdmin.service';

/**
 * رسوم قبول CP, القفل الحقيقي, ربط اتنين CP, أيام العلاقة.
 * In-memory fake; no database needed.
 */

let db: ReturnType<typeof makeDb>;

const ADMIN = 1;
const A = 10; // sender, 5000 coins
const B = 11; // recipient, 300 coins
const C = 12;
const ctx = { adminId: ADMIN, ip: '10.0.0.1' };
const user = (id: number) => db.rows('user').find((u) => u.id === id)!;
const txRows = () => db.rows('transaction').filter((t) => t.type === 'CP_ACCEPT_FEE');

const setFee = async (n: number) => {
  await db.appSetting.upsert({ where: { key: 'cp_accept_fee_coins' }, update: { value: String(n) }, create: { key: 'cp_accept_fee_coins', value: String(n) } });
};

/** Mirrors the shape of acceptCpRequest: claim + fee in ONE transaction. */
const acceptLike = (requestId: number, recipientId: number) =>
  db.$transaction(async (tx: any) => {
    const claimed = await tx.cpRequest.updateMany({ where: { id: requestId, status: 'pending' }, data: { status: 'accepting' } });
    if (!claimed.count) throw new CpError('ALREADY_RESOLVED', 'x');
    await assertNotCpLocked(recipientId, 'self', tx);
    const req = await tx.cpRequest.findUnique({ where: { id: requestId } });
    await assertNotCpLocked(req.senderId, 'other', tx);
    const fee = await chargeCpAcceptFee(recipientId, tx);
    await tx.cpRequest.update({ where: { id: requestId }, data: { status: 'accepted' } });
    return fee;
  });

beforeEach(() => {
  db = makeDb();
  db.seed('user', [
    { id: ADMIN, name: 'admin', displayId: 100001, coinsBalance: 0, cpLocked: false },
    { id: A, name: 'A', displayId: 100010, coinsBalance: 5000, cpLocked: false, cpFeaturedPartnerId: null },
    { id: B, name: 'B', displayId: 100011, coinsBalance: 300, cpLocked: false, cpFeaturedPartnerId: null },
    { id: C, name: 'C', displayId: 100012, coinsBalance: 0, cpLocked: false, cpFeaturedPartnerId: null },
  ]);
  db.seed('cpRequest', [{ id: 1, senderId: A, recipientId: B, giftId: 'ring', quantity: 1, totalCoins: 1000, status: 'pending' }]);
});

describe('رسوم قبول CP', () => {
  test('default 0 = free, nothing charged', async () => {
    assert.equal((await readCpSettings(db)).acceptFeeCoins, 0);
    assert.equal(await acceptLike(1, B), 0);
    assert.equal(user(B).coinsBalance, 300);
    assert.equal(txRows().length, 0);
  });

  test('fee charged once to the recipient with a CP_ACCEPT_FEE row', async () => {
    await setFee(100);
    assert.equal(await acceptLike(1, B), 100);
    assert.equal(user(B).coinsBalance, 200);
    assert.equal(user(A).coinsBalance, 5000);
    assert.equal(txRows().length, 1);
    assert.equal(txRows()[0]!.amountCoins, -100);
    assert.equal(txRows()[0]!.userId, B);
    // a second tap finds it resolved: no second charge
    await assert.rejects(acceptLike(1, B), (e: any) => e.code === 'ALREADY_RESOLVED');
    assert.equal(user(B).coinsBalance, 200);
    assert.equal(txRows().length, 1);
  });

  test('insufficient: 402, request stays pending, no charge, no row', async () => {
    await setFee(500);
    await assert.rejects(
      acceptLike(1, B),
      (e: any) => e.code === 'CP_ACCEPT_FEE_INSUFFICIENT' && e.status === 402 && e.message === 'رصيدك مش كفاية لرسوم قبول CP (500 كوينز)',
    );
    assert.equal(db.rows('cpRequest')[0]!.status, 'pending');
    assert.equal(user(B).coinsBalance, 300);
    assert.equal(txRows().length, 0);
  });

  test('policy patch saves the fee', async () => {
    const out = await updateCpPolicy({ acceptFeeCoins: 75 }, ctx, db);
    assert.equal(out.acceptFeeCoins, 75);
    await assert.rejects(updateCpPolicy({ acceptFeeCoins: -1 }, ctx, db), CpError);
  });
});

describe('القفل الحقيقي لـ CP', () => {
  test('lock / unlock flag + audit row', async () => {
    await adminSetCpLock(A, true, ctx, db);
    assert.equal(user(A).cpLocked, true);
    assert.equal(user(A).cpLockedById, ADMIN);
    assert.equal((await getUserCpOverview(A, db)).cpLocked, true);
    await adminSetCpLock(A, false, ctx, db);
    assert.equal(user(A).cpLocked, false);
    assert.equal(db.rows('adminAuditLog').length, 2);
  });

  test('locked sender / locked recipient get the Arabic errors', async () => {
    await adminSetCpLock(A, true, ctx, db);
    await assert.rejects(assertNotCpLocked(A, 'self', db), (e: any) => e.message === 'CP مقفول على حسابك');
    await assert.rejects(assertNotCpLocked(A, 'other', db), (e: any) => e.message === 'المستخدم ده مقفول عنده CP');
    await assertNotCpLocked(B, 'self', db); // unlocked is fine
  });

  test('locked recipient cannot accept; nobody can accept one a locked user sent', async () => {
    await adminSetCpLock(B, true, ctx, db);
    // Locking cancels open invitations either way (free) ...
    assert.equal(db.rows('cpRequest')[0]!.status, 'cancelled');
    // ... and the accept guard still holds for one that is pending anyway.
    await db.cpRequest.update({ where: { id: 1 }, data: { status: 'pending' } });
    await assert.rejects(acceptLike(1, B), (e: any) => e.message === 'CP مقفول على حسابك');
    assert.equal(db.rows('cpRequest')[0]!.status, 'pending');
    await adminSetCpLock(B, false, ctx, db);
    await adminSetCpLock(A, true, ctx, db);
    assert.equal(db.rows('cpRequest')[0]!.status, 'cancelled');
    await db.cpRequest.update({ where: { id: 1 }, data: { status: 'pending' } });
    await assert.rejects(acceptLike(1, B), (e: any) => e.message === 'المستخدم ده مقفول عنده CP');
    assert.equal(db.rows('cpRequest')[0]!.status, 'pending');
  });

  test('an existing pair is untouched by the lock', async () => {
    await adminLinkPair({ userA: 100010, userB: 100011, by: 'displayId' }, ctx, db);
    await adminSetCpLock(A, true, ctx, db);
    assert.equal(db.rows('cpPair').length, 1);
    // the send path only asserts the lock AFTER the existing-pair shortcut, so
    // gifts between partners never reach assertNotCpLocked; the pair stays.
    assert.equal(db.rows('cpPair')[0]!.userAId, A);
  });
});

describe('ربط اتنين CP من الداشبورد', () => {
  test('creates the pair (lower id first), no coins, cancels pending requests', async () => {
    const out = await adminLinkPair({ userA: 100011, userB: 100010, by: 'displayId', days: 10 }, ctx, db);
    const p = db.rows('cpPair')[0]!;
    assert.equal(p.userAId, A);
    assert.equal(p.userBId, B);
    assert.equal(p.giftId, null);
    assert.equal(daysSince(p.startedAt), 10);
    assert.equal(out.cancelledRequests, 1);
    assert.equal(db.rows('cpRequest')[0]!.status, 'cancelled');
    assert.equal(user(A).coinsBalance, 5000);
    assert.equal(user(B).coinsBalance, 300);
    assert.equal(db.rows('transaction').length, 0);
    assert.equal(db.rows('adminAuditLog').length, 1);
    assert.deepEqual(out.warnings, []);
  });

  test('rejects same user, unknown user, duplicate', async () => {
    await assert.rejects(adminLinkPair({ userA: 100010, userB: 100010, by: 'displayId' }, ctx, db), (e: any) => e.code === 'SELF_CP');
    await assert.rejects(adminLinkPair({ userA: 100010, userB: 999999, by: 'displayId' }, ctx, db), (e: any) => e.code === 'USER_NOT_FOUND');
    await adminLinkPair({ userA: 100010, userB: 100011, by: 'displayId' }, ctx, db);
    await assert.rejects(adminLinkPair({ userA: 100011, userB: 100010, by: 'displayId' }, ctx, db), (e: any) => e.code === 'PAIR_EXISTS');
    assert.equal(db.rows('cpPair').length, 1);
  });

  test('a racing second link (unique index, P2002) is 409 PAIR_EXISTS, not a 500', async () => {
    await adminLinkPair({ userA: 100010, userB: 100011, by: 'displayId' }, ctx, db);
    // The other link's pair committed after this one's existence check.
    const realFind = db.cpPair.findUnique.bind(db.cpPair);
    db.cpPair.findUnique = async () => null;
    try {
      await assert.rejects(
        adminLinkPair({ userA: 100011, userB: 100010, by: 'displayId' }, ctx, db),
        (e: any) => e instanceof CpError && e.code === 'PAIR_EXISTS' && e.status === 409,
      );
    } finally {
      db.cpPair.findUnique = realFind;
    }
    assert.equal(db.rows('cpPair').length, 1);
  });

  test('ignores the lock but warns', async () => {
    await adminSetCpLock(C, true, ctx, db);
    const out = await adminLinkPair({ userA: 100010, userB: 100012, by: 'displayId' }, ctx, db);
    assert.equal(db.rows('cpPair').length, 1);
    assert.equal(out.warnings.length, 1);
  });
});

describe('أيام العلاقة', () => {
  test('PATCH days moves startedAt so days-since == N, and the level ladder follows', async () => {
    await adminLinkPair({ userA: 100010, userB: 100011, by: 'displayId' }, ctx, db);
    const pairId = db.rows('cpPair')[0]!.id;
    await adminUpdatePair(pairId, { days: 45 }, ctx, db);
    const p = db.rows('cpPair')[0]!;
    assert.equal(daysSince(p.startedAt), 45);
    const cfg = await readCpSettings(db);
    const lvl = computeCpLevel({ cpValue: 0, createdAt: p.createdAt, startedAt: p.startedAt }, cfg);
    assert.equal(lvl.days, 45);
    assert.equal(lvl.level, 3); // ladder [0,7,30,90,365] -> 45 days = level 3
    const audit = db.rows('adminAuditLog')[db.rows('adminAuditLog').length - 1]!;
    assert.match(JSON.stringify(audit), /45/);
    const ov = await getUserCpOverview(A, db);
    assert.equal(ov.pairs[0]!.days, 45);
  });

  test('rejects negative / fractional days', async () => {
    await adminLinkPair({ userA: 100010, userB: 100011, by: 'displayId' }, ctx, db);
    const pairId = db.rows('cpPair')[0]!.id;
    await assert.rejects(adminUpdatePair(pairId, { days: -1 }, ctx, db), CpError);
    await assert.rejects(adminUpdatePair(pairId, { days: 1.5 }, ctx, db), CpError);
  });
});
