# Ghostpane protocol, version 2

The PC advertises `_ghostpane._tcp` over mDNS, with a TXT record `id=` holding
the first 16 hex digits of the SHA-256 of its certificate. The id only labels
the PC in lists: trust comes from the full fingerprint.

The Mac opens a TCP connection and starts TLS 1.2 or later. The PC's certificate
is self-signed. The Mac pins its SHA-256 fingerprint when pairing, and refuses
anything else from a paired PC. TLS session resumption is off, so that the
certificate is always checked.

Every message is `type: u8, length: u32 big-endian, payload`.

| Type | Direction | Payload |
|---|---|---|
| 1 hello | Mac to PC | version u8, may pair u8, token (32 bytes, zero if none), Mac name in UTF-8 |
| 2 status | PC to Mac | u8: 0 accepted, 1 enter the code, 2 not paired, 3 busy, 4 pairing locked, 5 wrong code, 6 wrong version |
| 3 commit | both | 32 bytes |
| 4 reveal | both | 32 bytes |
| 5 token | PC to Mac | 32 bytes |
| 6 monitor | PC to Mac | width, height, refresh rate in mHz, each u32 big-endian |
| 7 frame | Mac to PC | one HEVC frame, Annex B |
| 8 ack | PC to Mac | empty, once the frame has been handed to the player |
| 9 bye | PC to Mac | u8: 1 the user closed the video, 2 the player failed |

A paired Mac gets status 0, then the monitor, and starts sending frames.

## Pairing

If the token is unknown and the Mac may pair (the user asked for this
connection), the PC shows a random six-digit code and sends status 1. The user
types the code on the Mac. For each digit, in order:

1. The Mac sends a commit, then the PC sends its own.
2. The Mac reveals its nonce. The PC checks the Mac's commit.
3. The PC reveals its nonce. The Mac checks the PC's commit.

`commit = HMAC-SHA256(key: nonce, role | round | digit | certificate fingerprint)`
where nonce is 32 random bytes, role is `M` or `P`, round is 0 to 5 and digit is
0 to 9, one byte each.

Neither side sends the code. A machine in the middle presents another
certificate, so it cannot relay commits, and has to guess each digit before
seeing anything: one chance in a million per code. A wrong digit ends the
attempt and the code is never reused. Five failures in a row lock pairing for
five minutes.

The PC then sends a random token, which identifies the Mac from then on, and the
session goes on as for a paired Mac. The PC keeps only the token's SHA-256.

## Flow control

The Mac allows only a few frames without an ack. When the link is slow, it skips
frames before encoding them: the frame rate drops, latency does not grow.
