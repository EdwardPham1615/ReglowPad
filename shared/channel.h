// The byte stream between the Mac and the iPad, compiled into both apps. Over USB it is the bare socket; over Wi-Fi
// every write is encrypted and authenticated with the key the Mac gave the iPad through the cable (see channel.c).
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define CHANNEL_ID_SIZE 16
#define CHANNEL_KEY_SIZE 32

typedef struct channel channel;
/// Finds the key shared with the Mac `id`; false when it was never paired.
typedef bool (*channel_find_key)(void *context, const uint8_t id[CHANNEL_ID_SIZE], uint8_t key[CHANNEL_KEY_SIZE]);

channel *channel_plain(int fd);
/// Both ends prove they hold the key; NULL when the other one can't (or on a read timeout set on `fd`).
channel *channel_secure_mac(int fd, const uint8_t id[CHANNEL_ID_SIZE], const uint8_t key[CHANNEL_KEY_SIZE]);
channel *channel_secure_ipad(int fd, channel_find_key find_key, void *context);

/// One thread may read while another writes. False once the stream is closed or was tampered with.
bool channel_read(channel *c, void *buffer, size_t count);
bool channel_write(channel *c, const void *buffer, size_t count);
/// Does not close the socket.
void channel_free(channel *c);
