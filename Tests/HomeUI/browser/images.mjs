// A local image server for Home Control's rows: it stands in for a Jellyfin server's or a website's pictures, which the
// MMC fetches and serves to the page as art/<token>. It also serves what the MMC must not pass on.
import http from 'node:http';
import zlib from 'node:zlib';

const CRC_TABLE = Array.from({ length: 256 }, (_, n) => {
  let c = n;
  for (let k = 0; k < 8; k += 1) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});

function crc32(bytes) {
  let crc = 0xffffffff;
  for (const byte of bytes) crc = CRC_TABLE[(crc ^ byte) & 0xff] ^ (crc >>> 8);
  return (crc ^ 0xffffffff) >>> 0;
}

function chunk(type, data) {
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length);
  const body = Buffer.concat([Buffer.from(type, 'ascii'), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(body));
  return Buffer.concat([length, body, crc]);
}

/** A PNG of `width` × `height`: a diagonal gradient from `from` to `to`, each `[r, g, b]`. */
export function png(width, height, from, to) {
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header.set([8, 2, 0, 0, 0], 8);
  const rows = Buffer.alloc((width * 3 + 1) * height);
  for (let y = 0; y < height; y += 1) {
    const row = y * (width * 3 + 1);
    for (let x = 0; x < width; x += 1) {
      const share = (x / width + y / height) / 2;
      for (let channel = 0; channel < 3; channel += 1) {
        rows[row + 1 + x * 3 + channel] = Math.round(from[channel] + (to[channel] - from[channel]) * share);
      }
    }
  }
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', header),
    chunk('IDAT', zlib.deflateSync(rows)),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

/**
 * Starts a server on loopback that answers each path in `files` (`{type, body}`) and 404 for any other. `requests`
 * lists the paths asked for, in order; `url(path)` is a path's address. While a test sets `down`, it answers 503 to
 * everything, as a media server does that is still starting. A promise a test sets as `held` holds every answer back
 * until it resolves. With `unref`, the server does not keep the test's process alive, for one that is never closed.
 */
export async function startImageServer(files, { unref = false } = {}) {
  const requests = [];
  const images = { down: false, held: null };
  const server = http.createServer(async (request, response) => {
    requests.push(request.url);
    await images.held;
    if (images.down) {
      response.writeHead(503).end();
      return;
    }
    const file = files[request.url];
    if (!file) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, { 'Content-Type': file.type, 'Content-Length': file.body.length }).end(file.body);
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  if (unref) server.unref();
  const { port } = server.address();
  return Object.assign(images, {
    port,
    requests,
    url: (path) => `http://127.0.0.1:${port}${path}`,
    close: () => new Promise((resolve) => server.close(resolve)),
  });
}
