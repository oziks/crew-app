// Web Push from the engine itself, no server in between: the phone's browser gives a subscription (an endpoint at
// Apple's or Google's push service, and its keys); the engine signs each send with its own VAPID key (RFC 8292) and
// encrypts the message for that phone only (RFC 8291, aes128gcm). Only node:crypto.
import { createECDH, createHmac, createCipheriv, generateKeyPairSync, createPrivateKey, randomBytes, sign } from "node:crypto";
import { existsSync, readFileSync, writeFileSync } from "node:fs";

const b64u = (buf) => Buffer.from(buf).toString("base64url");
const unb64u = (s) => Buffer.from(String(s), "base64url");
const hmac = (key, data) => createHmac("sha256", key).update(data).digest();

// The engine's VAPID key pair, made once and kept with the phone's certificate: its public key in the raw form the
// browser wants as applicationServerKey.
export const vapidKeys = (file) => {
  if (file && existsSync(file)) return JSON.parse(readFileSync(file, "utf8"));
  const { privateKey } = generateKeyPairSync("ec", { namedCurve: "prime256v1" });
  const jwk = privateKey.export({ format: "jwk" });
  const keys = { jwk, publicKey: b64u(Buffer.concat([Buffer.from([4]), unb64u(jwk.x), unb64u(jwk.y)])) };
  if (file) writeFileSync(file, JSON.stringify(keys), { mode: 0o600 });
  return keys;
};

// The Authorization header for one push service: a JWT (ES256) for its origin, twelve hours.
export const vapidHeader = (endpoint, keys, { subject = "mailto:crew@example.com", now = Date.now() } = {}) => {
  const head = b64u(JSON.stringify({ typ: "JWT", alg: "ES256" }));
  const body = b64u(JSON.stringify({ aud: new URL(endpoint).origin, exp: Math.floor(now / 1000) + 12 * 3600, sub: subject }));
  const sig = sign("sha256", Buffer.from(`${head}.${body}`), { key: createPrivateKey({ key: keys.jwk, format: "jwk" }), dsaEncoding: "ieee-p1363" });
  return `vapid t=${head}.${body}.${b64u(sig)}, k=${keys.publicKey}`;
};

// The message, encrypted for one subscription (RFC 8291): a single aes128gcm record.
// ecdh: the sender's one-time key pair (tests pass their own).
export const encrypt = (payload, { p256dh, auth }, { salt = randomBytes(16), ecdh = null } = {}) => {
  const ua = unb64u(p256dh);
  if (!ecdh) { ecdh = createECDH("prime256v1"); ecdh.generateKeys(); }
  const as = ecdh.getPublicKey();
  const shared = ecdh.computeSecret(ua);
  const ikm = hmac(hmac(unb64u(auth), shared), Buffer.concat([Buffer.from("WebPush: info\0"), ua, as, Buffer.from([1])]));
  const prk = hmac(salt, ikm);
  const cek = hmac(prk, Buffer.from("Content-Encoding: aes128gcm\0\x01", "binary")).subarray(0, 16);
  const nonce = hmac(prk, Buffer.from("Content-Encoding: nonce\0\x01", "binary")).subarray(0, 12);
  const cipher = createCipheriv("aes-128-gcm", cek, nonce);
  const body = Buffer.concat([cipher.update(Buffer.concat([Buffer.from(payload), Buffer.from([2])])), cipher.final(), cipher.getAuthTag()]);
  const header = Buffer.alloc(21);
  salt.copy(header, 0);
  header.writeUInt32BE(4096, 16);
  header.writeUInt8(as.length, 20);
  return Buffer.concat([header, as, body]);
};

// One push. Resolves to the service's status: 201 sent; 404 or 410, the subscription is gone (the phone unsubscribed).
export const sendPush = async (subscription, message, keys, { fetchImpl = fetch, ttl = 3600 } = {}) => {
  const r = await fetchImpl(subscription.endpoint, {
    method: "POST",
    headers: { TTL: String(ttl), Urgency: "high", "Content-Encoding": "aes128gcm", "Content-Type": "application/octet-stream",
      Authorization: vapidHeader(subscription.endpoint, keys) },
    body: encrypt(JSON.stringify(message), subscription.keys),
  });
  return r.status;
};
