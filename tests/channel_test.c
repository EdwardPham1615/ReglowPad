// `make test`: the Wi-Fi channel over a socket pair. Good key, wrong key, unknown Mac, tampering, replay, reflection.
#undef NDEBUG
#include "../shared/channel.h"
#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static const uint8_t mac_id[16] = "a Mac", good[32] = "the shared key", bad[32] = "another key";
typedef struct { int fd; const uint8_t *key; channel *c; } ipad;

static bool find_key(void *context, const uint8_t id[16], uint8_t key[32]) {
    if (memcmp(id, mac_id, 16) != 0) return false;
    memcpy(key, context, 32);
    return true;
}
static void *accept_mac(void *p) {
    ipad *i = p;
    i->c = channel_secure_ipad(i->fd, find_key, (void *)i->key);
    if (!i->c) shutdown(i->fd, SHUT_RDWR);
    return NULL;
}
static channel *pair(int fds[2], const uint8_t *id, const uint8_t *key, ipad *other) {
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, fds) == 0);
    for (int i = 0; i < 2; i++) setsockopt(fds[i], SOL_SOCKET, SO_NOSIGPIPE, &(int){1}, sizeof(int));
    *other = (ipad){fds[1], good, NULL};
    pthread_t thread;
    pthread_create(&thread, NULL, accept_mac, other);
    channel *mac = channel_secure_mac(fds[0], id, key);
    if (!mac) shutdown(fds[0], SHUT_RDWR);
    pthread_join(thread, NULL);
    return mac;
}
typedef struct { channel *c; uint8_t *data; size_t size; int times; } job;
static void *send_all(void *p) {
    job *j = p;
    for (int i = 0; i < j->times; i++) assert(channel_write(j->c, j->data, j->size));
    return NULL;
}

int main(void) {
    int fds[2];
    ipad other;

    channel *mac = pair(fds, mac_id, good, &other);
    assert(mac && other.c);
    size_t size = 300000;  // both ways at once, read back in uneven pieces
    uint8_t *sent = malloc(size), *got = malloc(size);
    arc4random_buf(sent, size);
    job down = {mac, sent, size, 100}, up = {other.c, sent, 1000, 100};
    pthread_t a, b;
    clock_t start = clock();
    pthread_create(&a, NULL, send_all, &down);
    for (int i = 0; i < 100; i++) {
        assert(channel_read(other.c, got, 7) && channel_read(other.c, got + 7, size - 7));
        assert(memcmp(sent, got, size) == 0);
    }
    pthread_join(a, NULL);
    printf("30 MB encrypted, checked and decrypted in %.0f ms of CPU\n", 1000.0 * (clock() - start) / CLOCKS_PER_SEC);
    pthread_create(&b, NULL, send_all, &up);
    for (int i = 0; i < 100; i++) assert(channel_read(mac, got, 1000) && memcmp(sent, got, 1000) == 0);
    pthread_join(b, NULL);

    uint8_t wire[4 + 5 + 16];  // what travels is not the text, and a flipped bit, a replay or an echo is refused
    assert(channel_write(mac, "hello", 5) && recv(fds[1], wire, sizeof wire, MSG_WAITALL) == sizeof wire);
    assert(memcmp(wire + 4, "hello", 5) != 0);
    assert(write(fds[0], wire, sizeof wire) == sizeof wire && channel_read(other.c, got, 5) && memcmp(got, "hello", 5) == 0);
    assert(write(fds[0], wire, sizeof wire) == sizeof wire && !channel_read(other.c, got, 5));  // replayed
    assert(write(fds[1], wire, sizeof wire) == sizeof wire && !channel_read(mac, got, 5));      // reflected
    channel_free(mac); channel_free(other.c);

    for (int flip = 0; flip < (int)sizeof wire; flip++) {
        mac = pair(fds, mac_id, good, &other);
        assert(channel_write(mac, "hello", 5) && recv(fds[1], wire, sizeof wire, MSG_WAITALL) == sizeof wire);
        wire[flip] ^= 1;
        assert(write(fds[0], wire, sizeof wire) == sizeof wire);
        shutdown(fds[0], SHUT_WR);
        assert(!channel_read(other.c, got, 5));
        channel_free(mac); channel_free(other.c);
        close(fds[0]); close(fds[1]);
    }

    assert(!pair(fds, mac_id, bad, &other) && !other.c);                       // wrong key
    assert(!pair(fds, (const uint8_t *)"a stranger's Mac", good, &other) && !other.c);  // never paired
    puts("channel: ok");
}
