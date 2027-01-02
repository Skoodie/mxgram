#ifndef MX_UPDATE_VERSION_H
#define MX_UPDATE_VERSION_H

#include <stddef.h>
#include <string.h>

// The feed uses dotted ASCII decimal components, with no prerelease suffix.
// Compare decimal slices rather than converting to an integer (no overflow).
static inline int MxReleaseVersionIsValid(const char *version) {
    if (!version) return 0;
    size_t length = strlen(version);
    if (length == 0 || length > 96) return 0;
    unsigned components = 1, digits = 0;
    for (size_t index = 0; index < length; index++) {
        char value = version[index];
        if (value >= '0' && value <= '9') {
            if (++digits > 18) return 0;
        } else if (value == '.' && digits > 0) {
            if (++components > 8) return 0;
            digits = 0;
        } else {
            return 0;
        }
    }
    return digits > 0;
}

// Returns 0 for unsupported input; otherwise writes -1, 0 or 1 to order.
// Omitted trailing components are zero, so 13.5 == 13.5.0.
static inline int MxCompareReleaseVersions(const char *left, const char *right, int *order) {
    if (!order || !MxReleaseVersionIsValid(left) || !MxReleaseVersionIsValid(right)) return 0;
    *order = 0;
    while (*left || *right) {
        const char *leftEnd = left, *rightEnd = right;
        while (*leftEnd && *leftEnd != '.') leftEnd++;
        while (*rightEnd && *rightEnd != '.') rightEnd++;
        while (left < leftEnd && *left == '0') left++;
        while (right < rightEnd && *right == '0') right++;
        size_t leftLength = (size_t)(leftEnd - left), rightLength = (size_t)(rightEnd - right);
        if (leftLength != rightLength) {
            *order = leftLength > rightLength ? 1 : -1;
            return 1;
        }
        int compared = leftLength ? memcmp(left, right, leftLength) : 0;
        if (compared) {
            *order = compared > 0 ? 1 : -1;
            return 1;
        }
        left = *leftEnd ? leftEnd + 1 : leftEnd;
        right = *rightEnd ? rightEnd + 1 : rightEnd;
    }
    return 1;
}

#endif
