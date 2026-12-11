// A Home Control stand-in for the browser tests: one wss connection to mmc-sim's /hc, pinned to its certificate's
// SHA-256 as Home Control pins it (PinnedTls), that sends JSON messages and keeps the ones it receives. Just enough of
// RFC 6455 for protocol v1: masked text frames out; text, ping and close frames in, each in one frame.
import crypto from 'node:crypto';
import tls from 'node:tls';

const WAIT_MS = 5_000;
const GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

/** What Home Control sends to pair: a hello without a client key (docs/protocol/v1/fixtures/hello-pairing.json). */
export const HELLO_PAIRING = {
  type: 'hello',
  protocol: 1,
  hc: { version: '0.42.0' },
  features: ['control.v1'],
  deviceName: 'Living Room Mac',
};

/** A paired Home Control's hello: `clientKey` is the key mmc-sim gave it at pairing. */
export const helloPaired = (clientKey) => ({ ...HELLO_PAIRING, clientKey });

/**
 * Pairs with `sim` (which must answer prompts with accept), then connects again with the new key, as Home Control
 * does, and waits for the welcome. The second hello lists `features`. Returns the welcomed connection, with the key as
 * its `clientKey`, for connecting again later.
 */
export async function pairAndConnect(sim, features = HELLO_PAIRING.features) {
  const pairing = await connectHomeControl(sim);
  pairing.send(HELLO_PAIRING);
  const { clientKey } = await pairing.next('paired');
  pairing.drop();
  const control = await connectHomeControl(sim);
  control.send({ ...helloPaired(clientKey), features });
  await control.next('welcome');
  control.clientKey = clientKey;
  return control;
}

/** Connects to `sim`'s wss server and completes the WebSocket handshake. */
export async function connectHomeControl(sim) {
  const socket = tls.connect({ host: '127.0.0.1', port: sim.hcPort, rejectUnauthorized: false });
  await new Promise((resolve, reject) => {
    socket.once('secureConnect', resolve);
    socket.once('error', reject);
  });
  // Pinned, as Home Control does: the certificate must be the one mmc-sim announced.
  const fingerprint = crypto.createHash('sha256').update(socket.getPeerCertificate(true).raw).digest('hex');
  if (fingerprint.toUpperCase() !== sim.fingerprint.toUpperCase()) {
    socket.destroy();
    throw new Error('mmc-sim presented another certificate than the one it announced');
  }
  const client = new HomeControl(socket);
  await client.handshake(sim.hcPort);
  return client;
}

class HomeControl {
  constructor(socket) {
    this.socket = socket;
    /** Every message received, parsed. */
    this.messages = [];
    this.closed = false;
    this.waiters = new Set();
    this.buffer = Buffer.alloc(0);
    this.upgraded = false;
    socket.on('data', (data) => this.receive(data));
    socket.on('close', () => {
      this.closed = true;
      this.notify();
    });
    socket.on('error', () => {});
  }

  async handshake(port) {
    const key = crypto.randomBytes(16).toString('base64');
    const accepted = crypto.createHash('sha1').update(key + GUID).digest('base64');
    this.socket.write(
      [
        'GET /hc HTTP/1.1',
        `Host: 127.0.0.1:${port}`,
        'Upgrade: websocket',
        'Connection: Upgrade',
        `Sec-WebSocket-Key: ${key}`,
        'Sec-WebSocket-Version: 13',
        '',
        '',
      ].join('\r\n'),
    );
    await this.until(() => this.upgraded || this.closed, 'the WebSocket handshake');
    if (!this.upgraded) throw new Error('mmc-sim refused the WebSocket upgrade');
    // Header names are case-insensitive; the value is exact.
    const accept = this.head
      .split('\r\n')
      .map((line) => line.split(/:\s*/, 2))
      .find(([name]) => name.toLowerCase() === 'sec-websocket-accept')?.[1];
    if (accept !== accepted) throw new Error('mmc-sim answered the handshake with the wrong accept key');
  }

  /** Sends one JSON message as a masked text frame. */
  send(message) {
    this.frame(0x1, Buffer.from(JSON.stringify(message)));
  }

  /** Waits at most 5 s for a message of `type`, received already or yet to come. */
  async next(type) {
    await this.until(() => this.messages.some((message) => message.type === type), `a ${type} message`);
    return this.messages.find((message) => message.type === type);
  }

  /** Waits at most 5 s for mmc-sim to close the connection. */
  async waitUntilClosed() {
    await this.until(() => this.closed, 'the connection to close');
  }

  /** Ends the connection without a close frame, as a Home Control that gives up or crashes would. */
  drop() {
    this.socket.destroy();
  }

  types() {
    return this.messages.map((message) => message.type);
  }

  receive(data) {
    this.buffer = Buffer.concat([this.buffer, data]);
    if (!this.upgraded) {
      const end = this.buffer.indexOf('\r\n\r\n');
      if (end < 0) return;
      this.head = this.buffer.subarray(0, end).toString('latin1');
      this.buffer = this.buffer.subarray(end + 4);
      this.upgraded = this.head.startsWith('HTTP/1.1 101');
      this.notify();
      if (!this.upgraded) return;
    }
    for (;;) {
      if (this.buffer.length < 2) return;
      const opcode = this.buffer[0] & 0x0f;
      let length = this.buffer[1] & 0x7f;
      let offset = 2;
      if (length === 126) {
        if (this.buffer.length < 4) return;
        length = this.buffer.readUInt16BE(2);
        offset = 4;
      } else if (length === 127) {
        if (this.buffer.length < 10) return;
        length = Number(this.buffer.readBigUInt64BE(2));
        offset = 10;
      }
      if (this.buffer.length < offset + length) return;
      const payload = this.buffer.subarray(offset, offset + length);
      this.buffer = this.buffer.subarray(offset + length);
      if (opcode === 0x1) this.messages.push(JSON.parse(payload.toString('utf8')));
      if (opcode === 0x9) this.frame(0xa, payload);
      if (opcode === 0x8) {
        this.closeReason = payload.subarray(2).toString('utf8');
        this.frame(0x8, payload.subarray(0, 2));
        this.socket.end();
      }
      this.notify();
    }
  }

  frame(opcode, payload) {
    if (this.socket.destroyed) return;
    const mask = crypto.randomBytes(4);
    const header =
      payload.length < 126
        ? Buffer.from([0x80 | opcode, 0x80 | payload.length])
        : Buffer.from([0x80 | opcode, 0x80 | 126, payload.length >> 8, payload.length & 0xff]);
    const masked = Buffer.from(payload.map((byte, index) => byte ^ mask[index % 4]));
    this.socket.write(Buffer.concat([header, mask, masked]));
  }

  until(done, what) {
    if (done()) return Promise.resolve();
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.waiters.delete(waiter);
        reject(new Error(`Home Control saw no ${what} within ${WAIT_MS} ms`));
      }, WAIT_MS);
      const waiter = () => {
        if (!done()) return;
        clearTimeout(timer);
        this.waiters.delete(waiter);
        resolve();
      };
      this.waiters.add(waiter);
    });
  }

  notify() {
    for (const waiter of [...this.waiters]) waiter();
  }
}
