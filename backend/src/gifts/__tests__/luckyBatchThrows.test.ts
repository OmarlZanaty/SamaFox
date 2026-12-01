// Client 26/11: a lucky gift thrown to several mics advances the table counter
// by the quantity only, never by quantity x mics. Drives the real send-batch
// handler with its database steps replaced.
import test from 'node:test';
import assert from 'node:assert/strict';

// The socket server pulls the whole app in; the handler only asks it who sits
// where.
function stub(path: string, exports: unknown) {
  const file = require.resolve(path);
  require.cache[file] = { id: file, filename: file, loaded: true, exports } as any;
}
stub('../../services/socket.service', { giftSeatSnapshot: () => [] });
// Importing the entry point would start the HTTP server.
stub('../../index', {});
process.env.JWT_SECRET = process.env.JWT_SECRET || 'test';
process.env.JWT_REFRESH_SECRET = process.env.JWT_REFRESH_SECRET || 'test';

const giftService = require('../giftService');
const lucky = require('../lucky.service');
const operation = require('../giftOperation');

test('3 gifts to 4 mics enter the draw once, as 3 throws paid over 4 mics', async (t) => {
  const draws: any[] = [];
  const sends: any[] = [];
  t.mock.method(operation, 'runGiftOperation', async (_input: unknown, work: any) => ({
    replayed: false,
    body: await work({ tx: { user: { findUnique: async () => ({ coinsBalance: 0 }) } }, afterCommit: [], beforeCommit: [] }),
  }));
  t.mock.method(giftService, 'sendGiftAtomic', async (input: any) => {
    sends.push(input);
    return {
      transactionId: `t${input.recipientId}`, totalCoins: 30, recipientCoins: 3, senderBalance: 100,
      gift: { isLucky: true }, broadcast: false, lucky: null, luckySettled: [],
      event: { recipientId: input.recipientId, roomId: null },
    };
  });
  t.mock.method(lucky, 'getLuckyConfig', async () => ({}));
  t.mock.method(lucky, 'rollLucky', async (_tx: unknown, input: any) => {
    draws.push(input);
    return { own: { status: 'PENDING', multiplier: 0, payoutCoins: 0 }, settled: [] };
  });

  const { sendBatch } = require('../controller');
  const res: any = {
    locals: {},
    statusCode: 200,
    status(code: number) { this.statusCode = code; return this; },
    json(body: unknown) { this.body = body; return this; },
    setHeader() {},
  };
  await sendBatch({
    userId: 7, method: 'POST', baseUrl: '', path: '/gifts/send-batch',
    body: { giftId: 'g', recipientIds: [1, 2, 3, 4], roomId: null, quantity: 3 },
    headers: {}, header: () => undefined, get: () => undefined,
  } as any, res);

  assert.equal(res.statusCode, 200, JSON.stringify(res.body));
  assert.equal(sends.length, 4);
  assert.ok(sends.every((s) => s.deferLucky === true), 'no per-mic draw');
  assert.equal(draws.length, 1);
  assert.equal(draws[0].throws, 3);
  assert.equal(draws[0].mics, 4);
  assert.equal(draws[0].giftValue, 10);
});
