/* Zero-dependency C11 MAP_SHARED ShmRing Port matching arcus/internal/ringbuf/shm_ring.go.
 * Framing: Erlang Port {:packet, 4} (4-byte big-endian length prefix on stdin/stdout).
 */
#include <errno.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define SHM_HEADER_OFFSET 1024u

typedef struct {
    _Atomic uint64_t head;
    uint8_t _pad0[120];
    _Atomic uint64_t tail;
    uint8_t _pad1[120];
    _Atomic uint64_t total_sent;
    _Atomic uint64_t total_adm;
    _Atomic uint64_t total_ref;
    _Atomic uint64_t total_pruned;
    _Atomic uint64_t total_cleared;
    uint8_t _pad2[88];
} ShmRingHeader;

_Static_assert(sizeof(ShmRingHeader) == 384, "ShmRingHeader must be 384 bytes");
_Static_assert(offsetof(ShmRingHeader, tail) == 128, "tail must be at offset 128");
_Static_assert(offsetof(ShmRingHeader, total_sent) == 256, "total_sent must be at offset 256");

static int read_exact(int fd, uint8_t *buf, size_t n) {
    size_t off = 0;
    while (off < n) {
        ssize_t r = read(fd, buf + off, n - off);
        if (r == 0) return -1;
        if (r < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        off += (size_t)r;
    }
    return 0;
}

static int write_exact(int fd, const uint8_t *buf, size_t n) {
    size_t off = 0;
    while (off < n) {
        ssize_t w = write(fd, buf + off, n - off);
        if (w < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        off += (size_t)w;
    }
    return 0;
}

static uint32_t get_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static void put_be32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)((v >> 24) & 0xFFu);
    p[1] = (uint8_t)((v >> 16) & 0xFFu);
    p[2] = (uint8_t)((v >> 8) & 0xFFu);
    p[3] = (uint8_t)(v & 0xFFu);
}

static uint32_t get_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void put_le64(uint8_t *p, uint64_t v) {
    for (int i = 0; i < 8; i++) {
        p[i] = (uint8_t)((v >> (8 * i)) & 0xFFu);
    }
}

static int send_packet(const uint8_t *buf, uint32_t len) {
    uint8_t hdr[4];
    put_be32(hdr, len);
    if (write_exact(STDOUT_FILENO, hdr, 4) != 0) return -1;
    if (len > 0 && write_exact(STDOUT_FILENO, buf, len) != 0) return -1;
    return 0;
}

static int send_err(const char *msg) {
    size_t mlen = strlen(msg);
    if (mlen > 4096) mlen = 4096;
    uint8_t buf[1 + 4096];
    buf[0] = 1;
    memcpy(buf + 1, msg, mlen);
    return send_packet(buf, (uint32_t)(1 + mlen));
}

int main(void) {
    int shm_fd = -1;
    uint8_t *mapped = NULL;
    size_t total_size = 0;
    uint64_t slots = 0;
    uint32_t frame_bytes = 0;

    uint8_t *req = NULL;
    size_t req_cap = 0;
    uint8_t *resp = NULL;
    size_t resp_cap = 0;

    for (;;) {
        uint8_t len_buf[4];
        if (read_exact(STDIN_FILENO, len_buf, 4) != 0) {
            break;
        }
        uint32_t len = get_be32(len_buf);
        if (len == 0 || len > 16u * 1024u * 1024u) {
            send_err("invalid_packet_length");
            break;
        }
        if (len > req_cap) {
            uint8_t *next = (uint8_t *)realloc(req, len);
            if (!next) {
                send_err("oom");
                break;
            }
            req = next;
            req_cap = len;
        }
        if (read_exact(STDIN_FILENO, req, len) != 0) {
            break;
        }

        uint8_t op = req[0];
        if (op == 1) {
            if (mapped != NULL) {
                send_err("already_open");
                continue;
            }
            if (len < 11) {
                send_err("bad_open_args");
                continue;
            }
            uint8_t create_flag = req[1];
            uint32_t s = get_le32(req + 2);
            uint32_t fb = get_le32(req + 6);
            size_t plen = len - 10;
            if (s < 1 || fb < 64 || (fb % 64) != 0 || plen == 0 || plen > 4096) {
                send_err("invalid_shm_params");
                continue;
            }
            char path[4097];
            memcpy(path, req + 10, plen);
            path[plen] = '\0';

            size_t tsize = (size_t)SHM_HEADER_OFFSET + (size_t)s * (size_t)fb;
            int fd;
            if (create_flag != 0) {
                fd = open(path, O_CREAT | O_RDWR | O_TRUNC, 0600);
                if (fd < 0) {
                    send_err(strerror(errno));
                    continue;
                }
                if (ftruncate(fd, (off_t)tsize) != 0) {
                    int e = errno;
                    close(fd);
                    send_err(strerror(e));
                    continue;
                }
            } else {
                fd = open(path, O_RDWR, 0);
                if (fd < 0) {
                    send_err(strerror(errno));
                    continue;
                }
                struct stat st;
                if (fstat(fd, &st) != 0 || (size_t)st.st_size < tsize) {
                    int e = errno;
                    close(fd);
                    send_err(st.st_size < (off_t)tsize ? "shm_file_too_small" : strerror(e));
                    continue;
                }
            }

            void *ptr = mmap(NULL, tsize, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
            if (ptr == MAP_FAILED) {
                int e = errno;
                close(fd);
                send_err(strerror(e));
                continue;
            }

            shm_fd = fd;
            mapped = (uint8_t *)ptr;
            total_size = tsize;
            slots = (uint64_t)s;
            frame_bytes = fb;

            if (1u + frame_bytes > resp_cap) {
                uint8_t *next_resp = (uint8_t *)realloc(resp, 1u + frame_bytes);
                if (!next_resp) {
                    send_err("oom");
                    break;
                }
                resp = next_resp;
                resp_cap = 1u + frame_bytes;
            }

            uint8_t ok = 0;
            if (send_packet(&ok, 1) != 0) break;
        } else if (op == 2) {
            if (mapped == NULL) {
                send_err("not_open");
                continue;
            }
            if (len != 1u + frame_bytes) {
                send_err("bad_frame_len");
                continue;
            }
            ShmRingHeader *hdr = (ShmRingHeader *)mapped;
            uint8_t *payload = mapped + SHM_HEADER_OFFSET;

            atomic_fetch_add_explicit(&hdr->total_sent, 1, memory_order_relaxed);
            uint64_t head = atomic_load_explicit(&hdr->head, memory_order_relaxed);
            uint64_t tail = atomic_load_explicit(&hdr->tail, memory_order_acquire);
            if ((head - tail) >= slots) {
                atomic_fetch_add_explicit(&hdr->total_ref, 1, memory_order_relaxed);
                uint8_t full = 2;
                if (send_packet(&full, 1) != 0) break;
                continue;
            }
            uint64_t slot = head % slots;
            memcpy(payload + slot * (uint64_t)frame_bytes, req + 1, frame_bytes);
            atomic_fetch_add_explicit(&hdr->head, 1, memory_order_release);
            atomic_fetch_add_explicit(&hdr->total_adm, 1, memory_order_relaxed);
            uint8_t ok = 0;
            if (send_packet(&ok, 1) != 0) break;
        } else if (op == 3) {
            if (mapped == NULL) {
                send_err("not_open");
                continue;
            }
            ShmRingHeader *hdr = (ShmRingHeader *)mapped;
            uint8_t *payload = mapped + SHM_HEADER_OFFSET;
            uint64_t head = atomic_load_explicit(&hdr->head, memory_order_acquire);
            uint64_t tail = atomic_load_explicit(&hdr->tail, memory_order_relaxed);
            if (head == tail) {
                uint8_t empty = 3;
                if (send_packet(&empty, 1) != 0) break;
                continue;
            }
            uint64_t slot = tail % slots;
            resp[0] = 0;
            memcpy(resp + 1, payload + slot * (uint64_t)frame_bytes, frame_bytes);
            atomic_fetch_add_explicit(&hdr->tail, 1, memory_order_release);
            if (send_packet(resp, 1u + frame_bytes) != 0) break;
        } else if (op == 4) {
            if (mapped == NULL) {
                send_err("not_open");
                continue;
            }
            ShmRingHeader *hdr = (ShmRingHeader *)mapped;
            uint8_t sbuf[1 + 7 * 8];
            sbuf[0] = 0;
            put_le64(sbuf + 1, atomic_load_explicit(&hdr->head, memory_order_acquire));
            put_le64(sbuf + 9, atomic_load_explicit(&hdr->tail, memory_order_acquire));
            put_le64(sbuf + 17, atomic_load_explicit(&hdr->total_sent, memory_order_relaxed));
            put_le64(sbuf + 25, atomic_load_explicit(&hdr->total_adm, memory_order_relaxed));
            put_le64(sbuf + 33, atomic_load_explicit(&hdr->total_ref, memory_order_relaxed));
            put_le64(sbuf + 41, atomic_load_explicit(&hdr->total_pruned, memory_order_relaxed));
            put_le64(sbuf + 49, atomic_load_explicit(&hdr->total_cleared, memory_order_relaxed));
            if (send_packet(sbuf, sizeof(sbuf)) != 0) break;
        } else if (op == 5) {
            uint8_t ok = 0;
            send_packet(&ok, 1);
            break;
        } else {
            send_err("unknown_op");
        }
    }

    if (mapped != NULL) {
        munmap(mapped, total_size);
    }
    if (shm_fd >= 0) {
        close(shm_fd);
    }
    free(req);
    free(resp);
    return 0;
}
