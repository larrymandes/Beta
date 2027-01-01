#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Wire format shared with PawlyGramIPA.py. Packing is not encryption.
// The API credentials are part of the finished client, never Bazel inputs.
static inline bool PGReadClientConfig(const uint8_t *bytes, size_t count, int32_t *apiId, char hash[33]) {
    if (count != 20 || bytes == NULL) {
        return false;
    }
    const uint32_t value = ((uint32_t)bytes[0] << 24) | ((uint32_t)bytes[1] << 16)
        | ((uint32_t)bytes[2] << 8) | (uint32_t)bytes[3];
    if (value == 0 || value > INT32_MAX) {
        return false;
    }
    static const char hex[] = "0123456789abcdef";
    uint8_t nonzero = 0;
    for (size_t i = 0; i < 16; ++i) {
        const uint8_t byte = bytes[4 + i];
        nonzero |= byte;
        hash[2 * i] = hex[byte >> 4];
        hash[2 * i + 1] = hex[byte & 15];
    }
    hash[32] = '\0';
    *apiId = (int32_t)value;
    return nonzero != 0;
}
