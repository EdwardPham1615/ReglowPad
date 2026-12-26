// Wi-Fi security, with what CommonCrypto offers since iOS 9 (no AES-GCM, no TLS with a shared key there):
//   Mac -> iPad   "RGP1", Mac id (16), Mac nonce (32)
//   iPad -> Mac   iPad nonce (32), HMAC(key, "ipad" + transcript)
//   Mac -> iPad   HMAC(key, "mac" + transcript)               transcript = the hello above + iPad nonce
// Then one AES-128-CTR key and one HMAC-SHA256 key per direction, derived from the key and the transcript, so new
// for each connection. Record: u32 big-endian size, ciphertext, first 16 bytes of HMAC(record number + size +
// ciphertext). Not provided: forward secrecy; someone who records the traffic and later takes the key can read it.
#include "channel.h"
#include <CommonCrypto/CommonCryptor.h>
#include <CommonCrypto/CommonHMAC.h>
#include <arpa/inet.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define MAGIC "RGP1"
#define NONCE 32
#define HELLO (4 + CHANNEL_ID_SIZE + NONCE)
#define TRANSCRIPT (HELLO + NONCE)
#define TAG 16
#define MAX_RECORD ((16 << 20) + 64)  // the largest frame either app accepts, and its header

typedef struct {
    CCCryptorRef cipher;  // the CTR keystream runs on from one record to the next
    uint8_t mac_key[CC_SHA256_DIGEST_LENGTH];
    uint64_t number;
} direction;

struct channel {
    int fd;
    bool secure;
    direction in, out;
    uint8_t *record;  // the decrypted one being read
    size_t size, offset;
};

static bool read_all(int fd, void *buffer, size_t count) {
    uint8_t *p = buffer;
    while (count > 0) {
        ssize_t n = read(fd, p, count);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        p += n;
        count -= (size_t)n;
    }
    return true;
}

static bool write_all(int fd, const void *buffer, size_t count) {
    const uint8_t *p = buffer;
    while (count > 0) {
        ssize_t n = write(fd, p, count);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        p += n;
        count -= (size_t)n;
    }
    return true;
}

static bool equal(const uint8_t *a, const uint8_t *b, size_t count) {  // in constant time
    uint8_t difference = 0;
    for (size_t i = 0; i < count; i++) difference |= a[i] ^ b[i];
    return difference == 0;
}

static void derive(const uint8_t key[CHANNEL_KEY_SIZE], const char *label, const uint8_t transcript[TRANSCRIPT],
                   uint8_t out[CC_SHA256_DIGEST_LENGTH]) {
    CCHmacContext hmac;
    CCHmacInit(&hmac, kCCHmacAlgSHA256, key, CHANNEL_KEY_SIZE);
    CCHmacUpdate(&hmac, label, strlen(label) + 1);  // with its final 0, so no label is the start of another
    CCHmacUpdate(&hmac, transcript, TRANSCRIPT);
    CCHmacFinal(&hmac, out);
}

static bool set_up(direction *d, const uint8_t key[CHANNEL_KEY_SIZE], const uint8_t transcript[TRANSCRIPT],
                   const char *cipher_label, const char *mac_label) {
    uint8_t cipher_key[CC_SHA256_DIGEST_LENGTH];
    static const uint8_t iv[kCCBlockSizeAES128];  // zero is fine: the key serves for this one stream
    derive(key, cipher_label, transcript, cipher_key);
    derive(key, mac_label, transcript, d->mac_key);
    CCCryptorStatus status = CCCryptorCreateWithMode(kCCEncrypt, kCCModeCTR, kCCAlgorithmAES, ccNoPadding, iv, cipher_key,
                                                     kCCKeySizeAES128, NULL, 0, 0, kCCModeOptionCTR_BE, &d->cipher);
    memset_s(cipher_key, sizeof cipher_key, 0, sizeof cipher_key);
    return status == kCCSuccess;
}

channel *channel_plain(int fd) {
    channel *c = calloc(1, sizeof *c);
    if (c) c->fd = fd;
    return c;
}

static channel *secured(int fd, const uint8_t key[CHANNEL_KEY_SIZE], const uint8_t transcript[TRANSCRIPT], bool mac) {
    channel *c = channel_plain(fd);
    if (!c) return NULL;
    c->secure = true;
    if (set_up(mac ? &c->out : &c->in, key, transcript, "mac cipher", "mac record") &&
        set_up(mac ? &c->in : &c->out, key, transcript, "ipad cipher", "ipad record")) return c;
    channel_free(c);
    return NULL;
}

channel *channel_secure_mac(int fd, const uint8_t id[CHANNEL_ID_SIZE], const uint8_t key[CHANNEL_KEY_SIZE]) {
    uint8_t transcript[TRANSCRIPT], theirs[CC_SHA256_DIGEST_LENGTH], proof[CC_SHA256_DIGEST_LENGTH];
    memcpy(transcript, MAGIC, 4);
    memcpy(transcript + 4, id, CHANNEL_ID_SIZE);
    arc4random_buf(transcript + 4 + CHANNEL_ID_SIZE, NONCE);
    if (!write_all(fd, transcript, HELLO) || !read_all(fd, transcript + HELLO, NONCE) ||
        !read_all(fd, theirs, sizeof theirs)) return NULL;
    derive(key, "ipad", transcript, proof);
    if (!equal(theirs, proof, sizeof proof)) return NULL;
    derive(key, "mac", transcript, proof);
    return write_all(fd, proof, sizeof proof) ? secured(fd, key, transcript, true) : NULL;
}

channel *channel_secure_ipad(int fd, channel_find_key find_key, void *context) {
    uint8_t transcript[TRANSCRIPT], theirs[CC_SHA256_DIGEST_LENGTH], proof[CC_SHA256_DIGEST_LENGTH];
    uint8_t key[CHANNEL_KEY_SIZE];
    if (!read_all(fd, transcript, HELLO) || memcmp(transcript, MAGIC, 4) != 0 ||
        !find_key(context, transcript + 4, key)) return NULL;
    arc4random_buf(transcript + HELLO, NONCE);
    derive(key, "ipad", transcript, proof);
    channel *c = NULL;
    if (write_all(fd, transcript + HELLO, NONCE) && write_all(fd, proof, sizeof proof) &&
        read_all(fd, theirs, sizeof theirs)) {
        derive(key, "mac", transcript, proof);
        if (equal(theirs, proof, sizeof proof)) c = secured(fd, key, transcript, false);
    }
    memset_s(key, sizeof key, 0, sizeof key);
    return c;
}

/// `sealed` = u32 size, then the ciphertext.
static void record_tag(direction *d, const uint8_t *sealed, size_t size, uint8_t out[CC_SHA256_DIGEST_LENGTH]) {
    uint32_t number[2] = {htonl((uint32_t)(d->number >> 32)), htonl((uint32_t)d->number)};
    d->number++;
    CCHmacContext hmac;
    CCHmacInit(&hmac, kCCHmacAlgSHA256, d->mac_key, sizeof d->mac_key);
    CCHmacUpdate(&hmac, number, sizeof number);
    CCHmacUpdate(&hmac, sealed, 4 + size);
    CCHmacFinal(&hmac, out);
}

static bool next_record(channel *c) {
    free(c->record);
    c->record = NULL;
    c->size = c->offset = 0;
    uint32_t header;
    if (!read_all(c->fd, &header, 4)) return false;
    size_t size = ntohl(header), moved;
    if (size == 0 || size > MAX_RECORD) return false;
    uint8_t *sealed = malloc(4 + size + TAG), tag[CC_SHA256_DIGEST_LENGTH];
    if (!sealed) return false;
    memcpy(sealed, &header, 4);
    bool ok = read_all(c->fd, sealed + 4, size + TAG);
    if (ok) {
        record_tag(&c->in, sealed, size, tag);
        ok = equal(tag, sealed + 4 + size, TAG) &&
             CCCryptorUpdate(c->in.cipher, sealed + 4, size, sealed, size, &moved) == kCCSuccess && moved == size;
    }
    if (!ok) { free(sealed); return false; }
    c->record = sealed;
    c->size = size;
    return true;
}

bool channel_read(channel *c, void *buffer, size_t count) {
    if (!c->secure) return read_all(c->fd, buffer, count);
    uint8_t *p = buffer;
    while (count > 0) {
        if (c->offset == c->size && !next_record(c)) return false;
        size_t n = c->size - c->offset;
        if (n > count) n = count;
        memcpy(p, c->record + c->offset, n);
        c->offset += n;
        p += n;
        count -= n;
    }
    return true;
}

bool channel_write(channel *c, const void *buffer, size_t count) {
    if (!c->secure) return write_all(c->fd, buffer, count);
    if (count == 0) return true;
    if (count > MAX_RECORD) return false;
    uint8_t *sealed = malloc(4 + count + TAG), tag[CC_SHA256_DIGEST_LENGTH];
    if (!sealed) return false;
    uint32_t header = htonl((uint32_t)count);
    size_t moved;
    memcpy(sealed, &header, 4);
    bool ok = CCCryptorUpdate(c->out.cipher, buffer, count, sealed + 4, count, &moved) == kCCSuccess && moved == count;
    if (ok) {
        record_tag(&c->out, sealed, count, tag);
        memcpy(sealed + 4 + count, tag, TAG);
        ok = write_all(c->fd, sealed, 4 + count + TAG);
    }
    free(sealed);
    return ok;
}

void channel_free(channel *c) {
    if (!c) return;
    if (c->in.cipher) CCCryptorRelease(c->in.cipher);
    if (c->out.cipher) CCCryptorRelease(c->out.cipher);
    free(c->record);
    memset_s(c, sizeof *c, 0, sizeof *c);
    free(c);
}
