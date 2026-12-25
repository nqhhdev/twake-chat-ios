---
type: ADR
title: "ADR 0041: Send the pictures of an album as raw events with the batch key"
description: "Proposed: a send of two or more pictures or videos uploads each file and sends its m.image or m.video with sendRaw, carrying app.twake.chat.batch, encrypting the file in the app in an encrypted room; it has no local echo."
tags: [adr, media, albums, encryption]
status: draft
---
# ADR 0041: Send the pictures of an album as raw events with the batch key

**Status:** Proposed, 2026-11-26, for #210.

## Context
- Flutter and the web tie the files of one send with a UUID under `app.twake.chat.batch` on each file
  (`twake-on-matrix` `lib/domain/media_album/policy/media_batch_stamp.dart`); the reply goes on the first file only.
- iOS reads the key (`MediaBatch`) but `Timeline.sendImage` of the pinned SDK
  ([ADR 0015](0015-pin-matrix-rust-components-swift-26-04-01.md)) takes no extra content keys, so an iOS album
  shows as single pictures elsewhere. `sendGallery` (MSC4274) is read by neither client.
- `Room.sendRaw` encrypts the event in an encrypted room but not the file; `Client.uploadMedia` uploads bytes as they
  are.

## Decision
- A send of two or more pictures or videos gets one lowercase UUID; each of them is uploaded from its file
  (see Consequences) and sent with `Room.sendRaw` as `m.image` or `m.video`, with `body` (caption or file name),
  `filename`, `info` (size, mime type, width, height, blurhash, duration, thumbnail) and `app.twake.chat.batch`. The
  reply goes on the first file; in a thread each file carries the thread relation.
- In a room that is not known to be unencrypted, the file and its thumbnail are encrypted in the app as Matrix
  attachments v2 (AES-256-CTR, random 256-bit key and 64-bit IV with a zero counter, SHA-256 of the ciphertext,
  JWK key) and sent under `file` and `thumbnail_file`.
- A single picture, voice message or file keeps the SDK's send, with its local echo and progress.

## Consequences
**Good.** Albums from iOS group on Flutter and the web. **Costly.** An album has no local echo: the composer shows
"Sending…" with the upload progress of the whole batch, and a failed file is reported, not left to retry. The app
carries its own attachment encryption, tested against `openssl`. It encrypts file to file in 1 MiB chunks, so the
clear and encrypted bytes are never both held whole in memory. The pinned SDK cannot upload from a file:
`Client.uploadMedia` takes `Data`, and `sendImage`/`sendVideo`/`sendGallery` with a file source read the whole file
([`try_into_bytes_and_filename`](https://github.com/matrix-org/matrix-rust-sdk/blob/9d1a09c7908597a9f5180804d3ebe147d0a7f0b3/crates/matrix-sdk-ui/src/timeline/mod.rs#L1194-L1208)).
So the app uploads album files itself: `POST /_matrix/media/v3/upload` with `URLSession` from the clear or encrypted
file, with the session's access token. It follows no redirect. On 401 it makes one SDK request so the SDK refreshes
the token. It tries up to three times on 429 and 503, and on 502, 504 and lost connections only while the body has not
been sent whole, so a slow server does not get the file twice; it waits for an answer for five minutes. It honours
`Retry-After` and `retry_after_ms` up to 30 seconds and fails the file beyond that. Sign-out cancels the upload. After
an account switch a running send goes on as other sends do, until the old account's client closes. The room's
encryption is read again after the upload, and a file uploaded in the clear for a room that has become encrypted is
sealed and uploaded again. A single file keeps the SDK's send and is still held whole in memory. Files
waiting to be sent, clear and encrypted, live in the temporary `twake-chat/outgoing/<account slot>` folder, removed
after the send and at that account's sign-out; leftovers are removed at launch. **Alternatives rejected.** `sendGallery`: no other client reads it. Editing each picture after
sending to add the key: an edit does not change how clients group the original.

## When to revisit
The SDK accepts extra content keys on an upload, or Flutter and the web read MSC4274 galleries. The pinned SDK
([ADR 0043](0043-pin-matrix-rust-components-swift-26-11-23.md)) now has `UploadParameters.extraContentJson`, so moving
albums to the SDK's send, with its queue and local echo, is open to be decided.
