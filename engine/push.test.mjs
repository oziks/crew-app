import { test } from "node:test";
import assert from "node:assert/strict";
import { createECDH, createHmac, createDecipheriv, randomBytes, verify, createPublicKey } from "node:crypto";
import { encrypt, vapidKeys, vapidHeader, sendPush } from "./push.mjs";

const hmac = (k, d) => createHmac("sha256", k).update(d).digest();

// The phone's side of RFC 8291: what its browser does to read the message.
const decrypt = (body, ua, auth) => {
  const salt = body.subarray(0, 16);
  const idlen = body.readUInt8(20);
  const as = body.subarray(21, 21 + idlen);
  const shared = ua.computeSecret(as);
  const ikm = hmac(hmac(auth, shared), Buffer.concat([Buffer.from("WebPush: info\0"), ua.getPublicKey(), as, Buffer.from([1])]));
  const prk = hmac(salt, ikm);
  const cek = hmac(prk, Buffer.from("Content-Encoding: aes128gcm\0\x01", "binary")).subarray(0, 16);
  const nonce = hmac(prk, Buffer.from("Content-Encoding: nonce\0\x01", "binary")).subarray(0, 12);
  const data = body.subarray(21 + idlen);
  const d = createDecipheriv("aes-128-gcm", cek, nonce);
  d.setAuthTag(data.subarray(data.length - 16));
  const plain = Buffer.concat([d.update(data.subarray(0, data.length - 16)), d.final()]);
  assert.equal(plain.at(-1), 2, "a single, last record");
  return plain.subarray(0, -1).toString();
};

test("a push is readable by the phone it was made for, and only by it", () => {
  const ua = createECDH("prime256v1"); ua.generateKeys();
  const auth = randomBytes(16);
  const sub = { p256dh: ua.getPublicKey().toString("base64url"), auth: auth.toString("base64url") };
  const body = encrypt(JSON.stringify({ title: "#172 Stop lead" }), sub);
  assert.equal(JSON.parse(decrypt(body, ua, auth)).title, "#172 Stop lead");
  const other = createECDH("prime256v1"); other.generateKeys();
  assert.throws(() => decrypt(body, other, auth), "another phone cannot read it");
});

test("each send is signed with the engine's VAPID key, for the push service's origin", async () => {
  const keys = vapidKeys();
  const h = vapidHeader("https://web.push.apple.com/abc", keys, { now: 0 });
  const [, t, k] = h.match(/^vapid t=([^,]+), k=(.+)$/);
  assert.equal(k, keys.publicKey);
  const [head, body, sig] = t.split(".");
  assert.equal(JSON.parse(Buffer.from(body, "base64url")).aud, "https://web.push.apple.com");
  const pub = createPublicKey({ key: { kty: "EC", crv: "P-256", x: keys.jwk.x, y: keys.jwk.y }, format: "jwk" });
  assert.ok(verify("sha256", Buffer.from(`${head}.${body}`), { key: pub, dsaEncoding: "ieee-p1363" }, Buffer.from(sig, "base64url")));
  const ua = createECDH("prime256v1"); ua.generateKeys();
  const sent = [];
  const status = await sendPush({ endpoint: "https://web.push.apple.com/abc", keys: { p256dh: ua.getPublicKey().toString("base64url"), auth: randomBytes(16).toString("base64url") } },
    { title: "x" }, keys, { fetchImpl: async (url, o) => { sent.push({ url, o }); return { status: 201 }; } });
  assert.equal(status, 201);
  assert.equal(sent[0].o.headers["Content-Encoding"], "aes128gcm");
});
