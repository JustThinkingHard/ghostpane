// TCP link to the receiver. Protocol: the PC sends one text line,
// "GHOSTPANE 1 <width> <height> <hz>\n", then the Mac sends raw HEVC (Annex B).
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint32_t width, height;
    double hz;
} Monitor;

// Blocking, bounded to a few seconds. Returns a socket, or -1 with a message in err.
int netConnect(const char *host, const char *port, Monitor *monitor, char *err, size_t errSize);

// Sends everything. Returns 0, or an errno value.
int netSend(int fd, const void *data, size_t size);
