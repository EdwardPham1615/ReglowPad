// A ReglowPad iPad without the iPad, for tests/wifi.sh: fake_ipad <port> <iPad id> <Mac id> <key> <seconds> <delay ms>
// (ids and key in hex). Takes one Wi-Fi connection, says hello, counts pictures and answers them `delay` late.
#include "../shared/channel.h"
#include <arpa/inet.h>
#include <netinet/tcp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static uint8_t mac[CHANNEL_ID_SIZE], key[CHANNEL_KEY_SIZE];

static void unhex(const char *text, uint8_t *out, size_t count) {
    for (size_t i = 0; i < count; i++) sscanf(text + 2 * i, "%2hhx", &out[i]);
}

static bool find_key(void *context, const uint8_t id[CHANNEL_ID_SIZE], uint8_t out[CHANNEL_KEY_SIZE]) {
    (void)context;
    memcpy(out, key, sizeof key);
    return memcmp(id, mac, sizeof mac) == 0;
}

static void send_frame(channel *c, uint32_t type, const void *payload, size_t size) {
    uint8_t frame[2048];
    uint32_t header[4] = {htonl(1), htonl(type), 0, htonl((uint32_t)size)};
    memcpy(frame, header, 16);
    memcpy(frame + 16, payload, size);
    channel_write(c, frame, 16 + size);
}

int main(int argc, char **argv) {
    if (argc != 7) return 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    unhex(argv[3], mac, sizeof mac);
    unhex(argv[4], key, sizeof key);
    int listener = socket(AF_INET, SOCK_STREAM, 0), yes = 1;
    setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes);
    struct sockaddr_in address = {.sin_len = sizeof address, .sin_family = AF_INET, .sin_port = htons(atoi(argv[1]))};
    if (bind(listener, (struct sockaddr *)&address, sizeof address) || listen(listener, 1)) return perror("listen"), 1;
    alarm(40);
    int fd = accept(listener, NULL, NULL);
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof yes);
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes);
    channel *c = channel_secure_ipad(fd, find_key, NULL);
    if (!c) return puts("refused"), 1;
    puts("secured");
    char hello[1024];
    snprintf(hello, sizeof hello,
             "<plist version=\"1.0\"><dict><key>hardwareString</key><string>iPad2,7</string>"
             "<key>reglowPadVersion</key><string>test</string><key>reglowID</key><string>%s</string>"
             "<key>screenScale</key><integer>1</integer><key>viewSize</key><dict><key>Width</key><integer>1024</integer>"
             "<key>Height</key><integer>768</integer></dict></dict></plist>", argv[2]);
    send_frame(c, 100, hello, strlen(hello));

    time_t end = time(NULL) + atoi(argv[5]);
    uint32_t header[4], shown = 0, keyframes = 0;
    size_t bytes = 0;
    while (time(NULL) < end && channel_read(c, header, 16)) {
        uint32_t type = ntohl(header[1]), size = ntohl(header[3]);
        char *body = calloc(1, size + 5);
        if (!channel_read(c, body, size)) break;
        bool ping = type == 101 && !strcmp(body + 4, "ping");
        if (type == 107) {
            shown++;
            keyframes += ntohl(header[2]) == 100;
            bytes += size;
            usleep(atoi(argv[6]) * 1000);
        } else if (ping) {
            puts("ping");
        } else if (type == 101) {
            printf("text %s\n", body + 4);
            if (!strncmp(body + 4, "size:", 5)) {
                const char *ready = "<plist version=\"1.0\"><dict><key>eventName</key><string>ReadyToReceive</string></dict></plist>";
                send_frame(c, 104, ready, strlen(ready));
            }
        } else {
            printf("type %u\n", type);
        }
        if (type == 107 || ping) {
            uint32_t count = htonl(shown);
            send_frame(c, 201, &count, 4);
        }
        free(body);
    }
    printf("pictures %u, keyframes %u, %.1f Mb/s\n", shown, keyframes, bytes * 8e-6 / atoi(argv[5]));
}
