# Encrypted faxes

The sending phone encrypts each fax to the recipient address's key, so the
server stores and relays only data it cannot read. Written 2026-12-12 from
Nicholas's request in the Discord thread ("make a plan for encrypted faxes");
tracked in [issue #25](https://github.com/arfct/facsimile/issues/25).

Items marked **Proposed** are defaults until Nicholas settles them.

## Decisions

From Nicholas, 2026-12-12:

1. **The server cannot read a fax.** The text and photos are encrypted on the sending phone and decrypted only on a receiving station.

Made while writing this plan, all **Proposed**:

2. **One key per address,** shared by every station on the number or email address, moved from station to station by the stations themselves.
3. **HPKE** (RFC 9180, base mode, DHKEM(X25519, HKDF-SHA256), HKDF-SHA256, ChaCha20-Poly1305): CryptoKit on iOS, `com.google.crypto.tink:tink-android:1.24.0` on Android.
4. **Every fax is signed** with the sending address's Ed25519 key.
5. **The deep link carries the key's fingerprint,** 16 characters after the handle.
6. **Routing stays in the clear:** sender, recipient addresses, time, photo count, sizes.

## The key belongs to the address, not the station

Held delivery decides this. A station claimed on an address gets every fax to
that address still held, for up to 99 hours after it was sent
([guaranteed delivery](2026-12-12-guaranteed-delivery.md), decision 4). The
fax that prompted that rule was sent five minutes before the second station
existed. A sender cannot encrypt to a key that does not exist yet.

- **Per station:** the sender fetches every station's key and wraps the fax's content key once for each. No key ever moves between devices. A station claimed after the send has no wrap and cannot read the held fax, which is the case guaranteed delivery was written for. It also tells every sender how many devices each person has.
- **Per address (Proposed):** one X25519 key pair and one Ed25519 key pair for the address. The first station makes them. Each later station gets the private keys from a station that already has them, sealed so the server cannot read them. The sender wraps once per address, as `to` lists addresses today. A station that joins later reads the held faxes once it holds the key.

Per address costs a transfer step; per station costs held delivery. Held
delivery is a decision already made, so the key is per address.

### A new station gets the key from an old one

1. The new station claims as today (`POST /api/v1/stations` with a code, or a token for a bridge). The response carries the address's `key` (`{ kid, x25519, ed25519 }`, public halves) when one exists.
2. It makes a one-time X25519 **device key** and posts its public half: `POST /api/v1/key-requests { device }`, answered `201 { id }`.
3. Every other station on the address sees the request on its next poll: `GET /v1/stations/{id}/poll` answers `200 { "keyRequest": { id, name, device } }` before any transmission.
4. Both phones show the same **6-digit code**: SHA-256 of `facsimile/1 pair`, the request ID, the device public key and the `kid`, as a number mod 10^6. The old station shows the new station's name and the code, and offers `ALLOW` and `REFUSE` (**Proposed** labels). The user checks that the codes match.
5. On `ALLOW` the old station seals both private keys to the device key with HPKE (`info` = `facsimile/1 transfer` and the request ID) and posts them: `POST /v1/key-requests/{id}/grant { enc, ct }`.
6. The new station polls `GET /api/v1/key-requests/{id}`, opens the grant, checks that the public halves it derives hash to `kid`, stores the keys, and reports `PUT /v1/stations/{id}/key { kid }`. Only then does the server enqueue held faxes for it.

The code is what stops the server from posting its own device key in step 2:
the old phone would then show a code the new phone does not. A request not
granted in 99 hours is deleted.

### No old station: a new key

When no station on the address can approve (one phone, lost or reset), the
new station offers `NEW KEY` (**Proposed**) after the request has waited, or
at once if the address has no other station. Proof is the claim itself: a
code sent to the number or address, as today.

- The new station makes a new key pair and publishes it: `PUT /api/v1/key { x25519, ed25519 }`. The address's `kid` changes.
- **Proposed:** held faxes sealed to the old `kid` are not delivered to stations holding the new one; at those stations they end as `FAIL` reason `key-replaced`, so the sender's report says so. A station still holding the old key keeps receiving them until they expire.
- Stations holding the old key see the change on their next poll and must ask the new station for the key, as in the steps above.
- Senders see a key-change warning (below).

Anyone who can receive the code can replace the key. That is the same person
who can claim the number and read every later fax today; the warning to
senders is the difference.

## Primitives

Both platforms have everything with one new dependency on Android.

- **iOS:** deployment target 26.0 (`ios/project.yml`). CryptoKit has `HPKE` (iOS 17 and later) with ciphersuite `.Curve25519_SHA256_ChachaPoly`, `Curve25519.Signing` for Ed25519, `ChaChaPoly` and `SHA256`. No package is added.
- **Android:** `minSdk = 31` (`android/app/build.gradle.kts`). `tink-android` 1.24.0 is the current release and supports API 24 and later. Its `HybridEncrypt`/`HybridDecrypt` implement HPKE with this suite; its release notes for 1.17.0 say it uses Conscrypt's X25519 from API 31. `Ed25519Sign` and `Ed25519Verify` come from the same artifact. BouncyCastle is not needed.
- **Content encryption:** ChaCha20-Poly1305 with a random 32-byte content key, from `ChaChaPoly` on iOS and Tink's `ChaCha20Poly1305` on Android.
- **Private keys on iOS** go in the Keychain, `kSecClassGenericPassword`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, in the app's own access group. The share extension and the widget only send or show, so they never read it. The station token, by contrast, is in a plain file (`ios/Shared/FaxStore.swift`); the key does not follow that example.
- **Private keys on Android** are stored wrapped by an AES-GCM key in the Android Keystore, as `TokenVault.kt` does for the token. `allowBackup="false"` in the manifest keeps them out of backups.
- Neither platform's hardware keystore holds X25519 and Ed25519 keys for these operations at API 31 or in the Secure Enclave, so the raw keys are in app memory while in use.

## The wire

### What is encrypted and what is not

| Field | Server sees | Why |
|---|---|---|
| HTML (form, checks, `RE`, message) | No | Content |
| Photos | No | Content |
| `from`, `to`, date, ref, photo count | Yes | Routing and the report |
| Ciphertext sizes, key IDs | Yes | Storage and wrapping |

The form name and check boxes are inside the HTML, so the server no longer
knows which cover sheet a fax uses.

### The envelope, version 1

`POST /api/v1/faxes` takes `sealed` in place of `html`:

```json
{
  "id": "…", "to": ["+15125550142", "~7K3M9QXA2F"], "photos": ["…"],
  "sealed": {
    "v": 1,
    "from": "R8T49QXA2F7K3M0C",
    "keys": [{ "to": "+15125550142", "kid": "…", "enc": "<b64 32 B>", "ct": "<b64 48 B>" }],
    "body": "<b64 ChaCha20-Poly1305 ciphertext>",
    "sig": "<b64 64 B>"
  }
}
```

- **Content key.** The sender makes one random 32-byte key `K` per fax.
- **`keys`:** one entry per address in `to`, `K` sealed with HPKE to that address's X25519 key. `info` is `facsimile/1 key`, the fax `id`, the address as written in `to` and the `kid`. Tink's hybrid API passes `contextInfo` as HPKE `info` with empty AAD, so all binding goes in `info`.
- **`body`:** the UTF-8 JSON `{ "html": "…", "handle": "…", "kid": "…" }` sealed with `K`, nonce 0, AAD `facsimile/1 body` and the fax `id`. `handle` and `kid` are the sender's, for the reply link a cover sheet prints (below).
- **Photos:** each JPEG sealed with `K`, nonce `n + 1` for photo `n`, AAD `facsimile/1 photo`, the fax `id` and `n`, then uploaded as today with `content-type: application/vnd.facsimile.sealed`. Both apps upload JPEG only (`uploadPhoto(id:jpeg:)` in `APIClient.swift`, `"image/jpeg"` in `ApiClient.kt`), so the type needs no field. Counter nonces are safe because `K` is used for one fax.
- **`sig`:** Ed25519 by the sending address over SHA-256 of `facsimile/1 sig`, the `id`, `from`, each `keys` entry's `to` and `kid`, and SHA-256 of `body` and of each photo's ciphertext.
- **`v`** is the format version. A station that gets an unknown `v` reports `failed` reason `unknown-version`, and the fax stays held for a newer app.

The server checks shape only: `v` is 1, every claimed address in `to` has one
`keys` entry with its current `kid`, sizes are within limits. A stale `kid`
answers `409 { "error": "key-changed", "keys": [...] }` with the current
public keys. `sanitize()` does not run.

**Storage:** the envelope as `faxes/<id>.sealed` in R2 in place of
`faxes/<id>.html`; `faxes` gains `sealed INTEGER` (the version, `NULL` for
plaintext). A polled transmission carries `sealed` with `keys` cut to the one
entry for the station's address, and no `html`.

### Size limits

**Proposed:** the 16 KB limit applies to the plaintext HTML before filtering,
checked by the sending app and again by the receiving app after decrypting.
The server can check only the ciphertext: `body` at most 16,384 bytes of HTML
plus the JSON wrapper (**Proposed:** 17,408 bytes decoded) plus the 16-byte
tag. Today the limit applies after the server's filter; app-built payloads
(`Payload.swift`, `Payload.kt`) are already filtered, so the change affects
no fax the apps make. A full body in base64 with 32 key entries (108
characters each) is under 30 KB, inside `MAX_BODY_BYTES` (64 KB). Photos stay
at 2 MB, plus the 16-byte tag.

The renderer's own check (`render.js`, `sanitize`) refuses only HTML over
`maxBytes * 4`, so the receiving app checks 16,384 itself before rendering.

### New endpoints

| Request | Response | Who |
|---|---|---|
| `POST /api/v1/stations` gains `key` | `{ kid, x25519, ed25519 }`, or `null` | Claiming station |
| `PUT /api/v1/key` | `204`; replaces the address's key | Station on the address |
| `POST /api/v1/keys` `{ to: [...] }` | `{ keys: [{ to, kid, x25519, ed25519 }], recipients }` | Verified sender |
| `POST`/`GET /api/v1/key-requests…`, `POST /v1/key-requests/{id}/grant`, `PUT /v1/stations/{id}/key` | As in the transfer above | Stations on the address |

- Migration `0004`: `address_keys (number TEXT PRIMARY KEY REFERENCES numbers (number), kid TEXT NOT NULL, x25519 TEXT NOT NULL, ed25519 TEXT NOT NULL, created INTEGER NOT NULL)`, `key_requests (id, number, station, device, enc, ct, created)`, and `stations.kid`.
- **`POST /api/v1/keys` tells anyone with a verified station whether an address is claimed,** with no fax sent. `POST /faxes` answers `404 unclaimed` today, so the fact is already exposed; what changes is that the probe is silent, because today a probe to a claimed number delivers a fax. **Proposed:** the same `404 unclaimed` per recipient, verified senders only, 60 distinct addresses an hour per station (`429` beyond), counted by hash as `verification_requests` is. The apps fetch keys only for the addresses being faxed, never for the address book, so the first-build rule that contacts stay on the phone holds.
- A `~handle` in `to` (deep links, #22) is looked up the same way and answered with the `~handle`, never the address.
- **Key change notification:** a send with a stale `kid` gets `409 key-changed`; a station holding a stale `kid` gets `{ "keyChanged": kid }` on poll.

## Sanitizing moves to the receiving app

`server/src/sanitize.ts` filters with HTMLRewriter and cannot run on
ciphertext. The receiving check already exists in both apps, because both load
the same bundled renderer: iOS loads `public/render/index.html` with
`loadFileURL` (`ios/Facsimile/FaxRenderer.swift`), Android serves it through
`WebViewAssetLoader` (`FaxRenderer.kt`). That page:

- filters every payload again before drawing: `const payload = sanitize(t.html, photos.length)` in `render.js`, which rebuilds allowed nodes with `DOMParser` and inserts nothing from the parsed document;
- sets `default-src 'none'; script-src 'self'; … img-src 'self' data: blob:; base-uri 'none'; form-action 'none'` in its meta Content Security Policy.

The apps decrypt, put the HTML into the transmission as `html`, turn photos
into `data:` URLs as `Station.swift` already does, and call `render` as now.
What is lost is the server's second filter and its rejection of a bad
`photo:N` at send time. `sanitize.ts` and its tests stay for plaintext faxes
until the cut-over, then go.

## Trust

The server hands out public keys, so it could hand out its own. Three things
limit that.

- **Trust on first use.** The app pins each address's `kid` the first time it faxes it or receives from it, in `people.json` and the recents in the app group, so the share extension checks pins too.
- **Key change warning.** When a pinned address answers a new `kid`, the compose sheet marks that recipient and asks before sending. **Proposed** wording, for `wording.md`: `NICHOLAS HAS A NEW KEY. THIS HAPPENS WHEN THEY SET UP AGAIN.` with `SEND` and `CANCEL`. A received fax signed by a new key for a pinned sender prints as usual and is marked on the roll.
- **Fingerprint in the link.** A link carries the `kid`, so a person who gets it by another route (a sheet handed over, a link sent in Messages) pins the right key before the server is asked.

### The link format

```
https://facsimile.fyi/to/<HANDLE>.<KID>/<NAME>
facsimile://to/<HANDLE>.<KID>/<NAME>
```

- **`kid`** is the first 80 bits of SHA-256 of `facsimile key 1`, the X25519 public key and the Ed25519 public key: 16 Crockford base32 characters, read as #22 reads the handle. **Proposed:** 80 bits. Substituting a key with the same fingerprint takes a second preimage of an 80-bit hash.
- **`.` then the `kid`** is in the handle segment, not a query: `?` and `=` are outside the QR alphanumeric set, and `.` is in it. A link with no `.` is a #22 link without a fingerprint, pinned on first use.
- **QR size does not change** from the #22 plan at 80 bits. `HTTPS://FACSIMILE.FYI/TO/7K3M9QXA2F.R8T49QXA2F7K3M0C/MARGOT` is 59 characters: version 3 at level M (61 alphanumeric). With a 32-character name it is 85: version 4 (90). A 100-bit `kid` (20 characters) makes the first 63, version 4.
- **What the user sees:** the add sheet shows the `kid` under the handle in groups of four (`R8T4 9QXA 2F7K 3M0C`); a person added from a link with a `kid` is marked checked. Setup shows the station's own `kid` the same way.
- **The sheet's link** comes from `handle` and `kid` inside the signed `body`, not from `from` in the transmission, so the server cannot change it. Without the signature it could forge the whole fax, link included; that is why decision 4 is in version 1.

For the person who receives the fax that printed it, the link verifies
nothing the signature did not already: both reached them through the server.

**Decided** (Nicholas, 2026-12-12): #22 shipped without the `kid` (#28), so
sheets already print links with no fingerprint. Those stay valid as links
pinned on first use. The parsers in both apps (`DeepLink.swift`,
`DeepLink.kt`) reject a handle segment that is not 10 characters, so they and
the server's `/to/` page must accept the `.KID` suffix before any sheet prints
one.

## Bridges and printers

- **Phone as bridge** (the receipt-printers plan, decision 3) is unchanged: the phone decrypts, renders and prints the PNG over Bluetooth. The printer never sees the server.
- **A bridge that polls** (kind `bridge`, which exists in `0001_init.sql` and `claim()` but has no client in the repository) is a station like a phone: **Proposed:** it makes a device key and gets the address key by transfer. It joins with a station's token, so the station adding it grants the request at once without the code, both being in the same person's hands. A Python bridge needs HPKE and Ed25519 in Python.
- **Printers that fetch from the server themselves** (Epson Server Direct Print, Star CloudPRNT, path 2 in issue #1) receive printer markup made by the server, which then reads the fax. **Proposed:** they are not supported for encrypted faxes; they are fed by a phone.

## Moving from plaintext

1. **Server first.** Key endpoints, `sealed` accepted beside `html`. Plaintext faxes behave as today.
2. **Apps.** On first launch each station publishes a key (first on the address) or asks for one. Sending seals when every claimed address in `to` has a key, and sends plaintext otherwise. Receiving handles both. The server hands a sealed transmission only to a station whose `kid` matches; an older app on a keyed address waits until it updates, within the 99-hour hold.
3. **Cut-over.** **Proposed:** when Nicholas sets the date, after the logs show no plaintext fax accepted for 7 days (`fax-accepted` gains `sealed: 0|1`, a count, not content). From then `POST /faxes` with `html` answers `426 { "error": "upgrade-required" }`, and an address with no key is `409 no-key` for that recipient.

Facsimile is in testing (`site/privacy.html`), so the transition is between
test builds.

## Policy and site text

- `site/privacy.html`, "The short version", the item "Faxes are not encrypted end to end. The server can read a fax while it holds it." becomes: the text and photos are encrypted on the sending phone and only the receiving phones can read them.
- Same file, "Security": "Faxes are not encrypted end to end: the server can read a fax's text and photos while it holds them. Don't fax anything you would not write on a postcard." becomes the same statement plus what the server still sees.
- Same file, "What is collected, and why", "The text and photos of a fax are held on the server…": held encrypted; and "How long it is kept" names the encrypted text and photos.
- Same file, "What is collected, and why", a new item: the address's public keys and the record of key requests (which station asked, when, granted or not).
- `site/index.html`, `<h3>Not encrypted end to end</h3>` and its paragraph ("A fax travels over HTTPS, but the server can read it while it holds it…").
- `site/support.html`, the second-phone answer ("Set Facsimile up on the second phone…"): the first phone approves the second and the codes must match; without the first phone, earlier held faxes cannot be read.

What the server still sees: the sending station and address, each recipient
address, names, times, attempts and results, photo count, the size of the
encrypted HTML and photos (so a long message looks long), public keys, key
fingerprints, which stations hold the key, and which addresses a station
looked up. Cloudflare still sees network addresses.

Each item changes with the cut-over, not before: until then plaintext faxes
exist.

## Phases

Each ends in a test that runs.

1. **Format and fixtures.** `docs/fixtures/envelope-v1.json`: fixed address keys, envelopes, photo ciphertexts, signatures and expected plaintexts, plus bad cases (wrong `kid`, changed `to`, swapped photo, bad signature, `v: 2`). Made by `tools/envelopes.py`, an HPKE base-mode implementation over `cryptography` checked against RFC 9180 Appendix A.2.1 (DHKEM(X25519, HKDF-SHA256), ChaCha20Poly1305). Exit test: the script reproduces the RFC vector and the fixtures.
2. **Server.** Migration `0004`, the endpoints, `sealed` on send and poll, kid matching, held faxes enqueued on `PUT key`, `409 key-changed`, the lookup limit. Exit test: vitest sends a sealed fax whose plaintext holds a marker string and asserts that no R2 object, D1 row or log line contains it; a second station gets the held fax only after reporting its `kid`; a stale `kid` gets `409`; a key replacement ends old-key transmissions as `key-replaced`.
3. **iOS.** Keys, Keychain, sealing in `Shared/Sender.swift`, opening in `Station.swift`, the transfer sheet, pins and the warning. Exit test: `FacsimileTests` opens every fixture and rejects every bad case, and seals and opens its own; on two simulators against `wrangler dev`, a second station is approved by code and renders a fax held before it joined.
4. **Android.** The same with Tink. Exit test: the same fixtures as unit tests; an iOS simulator sends to an Android emulator and back, with screenshots of both rolls.
5. **Links and sheets.** The `.KID` suffix in #22's parser fixtures and the cover sheet's link from the signed `body`. Exit test: the parser fixtures in both apps; a QR code read back from a 384-dot render has the `kid`.
6. **Cut-over and text.** Plaintext refused, `sanitize.ts` removed, the site and policy changed. Exit test: vitest `html` gets `426`; `test/site.test.ts` checks the new privacy sentences.

## Open

1. Key per address with transfer (Proposed) or per station.
2. The transfer approved on an old station by matching codes (Proposed), or by tap alone.
3. Held faxes for a replaced key: ended as `key-replaced` (Proposed) or left to expire.
4. Sender signatures in version 1 (Proposed) or later.
5. Fingerprint length: 80 bits (Proposed, no QR change) or 100 bits (version 4 for short names).
6. Key lookup limit: 60 addresses an hour per station (Proposed).
7. Server-fed printers unsupported for encrypted faxes (Proposed).
8. When plaintext is refused: Nicholas's date, after 7 days with none (Proposed).
9. Labels and warning text: `ALLOW`, `REFUSE`, `NEW KEY`, the key-change line.
10. Whether a received fax from a sender whose key changed is marked, held for approval, or printed without a mark.

## Not verified

- That a CryptoKit HPKE ciphertext opens in Tink's `HybridDecrypt` with a RAW-prefix HPKE key and the same `info`, and the reverse. Phase 1's fixtures are where this is found out.
- Whether Tink 1.24.0's HPKE takes externally made raw X25519 keys without a Tink keyset wrapper beyond `HpkePrivateKey.create`.
- Android Keystore support for X25519 or Ed25519 at API 31; this plan assumes none and wraps the keys.
- Whether a notification service extension will need to decrypt (it would need the Keychain item in the app group's access group). No such extension exists.
- How many characters of the link's text line fit on the 384-dot sheet in Roboto Mono at the footer caption size, with the 17 added characters.
- Python HPKE for a bridge: `cryptography` has the parts; a packaged HPKE was not checked.
- Nothing here has run. No code was written for this plan.
