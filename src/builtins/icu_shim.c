// C shim for the ICU C API.
//
// Zig's translate-c cannot expand ICU's versioned symbol-renaming macros
// (`u_strFromUTF8` becomes `u_strFromUTF8_78`). Keeping the ICU calls in a
// tiny C translation unit lets the C preprocessor and linker resolve those
// names portably for whichever ICU version the system provides.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <unicode/ucasemap.h>
#include <unicode/ucol.h>
#include <unicode/unorm2.h>
#include <unicode/ustring.h>

static char *copy_bytes(const uint8_t *src, int32_t len) {
    char *out = (char *)malloc((size_t)len + 1);
    if (out == NULL) return NULL;
    if (len > 0) memcpy(out, src, (size_t)len);
    out[len] = 0;
    return out;
}

char *lou_icu_normalize(int form, const uint8_t *src, int32_t src_len, int32_t *out_len) {
    if (src_len < 0 || out_len == NULL) return NULL;

    UErrorCode status = U_ZERO_ERROR;
    const UNormalizer2 *normalizer = NULL;
    switch (form) {
        case 0: normalizer = unorm2_getNFCInstance(&status); break;
        case 1: normalizer = unorm2_getNFDInstance(&status); break;
        case 2: normalizer = unorm2_getNFKCInstance(&status); break;
        case 3: normalizer = unorm2_getNFKDInstance(&status); break;
        default: return NULL;
    }
    if (U_FAILURE(status) || normalizer == NULL) return NULL;

    const int32_t utf16_cap = src_len + 1;
    UChar *utf16 = (UChar *)malloc((size_t)utf16_cap * sizeof(UChar));
    if (utf16 == NULL) return NULL;
    int32_t utf16_len = 0;
    u_strFromUTF8(utf16, utf16_cap, &utf16_len, (const char *)src, src_len, &status);
    if (U_FAILURE(status)) { free(utf16); return NULL; }

    const int32_t norm_cap = utf16_len * 4 + 8;
    UChar *normalized = (UChar *)malloc((size_t)norm_cap * sizeof(UChar));
    if (normalized == NULL) { free(utf16); return NULL; }
    const int32_t norm_len = unorm2_normalize(normalizer, utf16, utf16_len, normalized, norm_cap, &status);
    free(utf16);
    if (U_FAILURE(status)) { free(normalized); return NULL; }

    const int32_t utf8_cap = norm_len * 4 + 1;
    uint8_t *utf8 = (uint8_t *)malloc((size_t)utf8_cap);
    if (utf8 == NULL) { free(normalized); return NULL; }
    int32_t utf8_len = 0;
    u_strToUTF8((char *)utf8, utf8_cap, &utf8_len, normalized, norm_len, &status);
    free(normalized);
    if (U_FAILURE(status)) { free(utf8); return NULL; }

    char *result = copy_bytes(utf8, utf8_len);
    free(utf8);
    if (result != NULL) *out_len = utf8_len;
    return result;
}

char *lou_icu_change_case(int upper, const char *locale, const uint8_t *src, int32_t src_len, int32_t *out_len) {
    if (src_len < 0 || out_len == NULL) return NULL;
    const char *locale_name = (locale == NULL) ? "" : locale;

    UErrorCode status = U_ZERO_ERROR;
    UCaseMap *csm = ucasemap_open(locale_name, 0, &status);
    if (U_FAILURE(status) || csm == NULL) return NULL;

    const int32_t capacity = src_len * 4 + 16;
    uint8_t *out = (uint8_t *)malloc((size_t)capacity + 1);
    if (out == NULL) { ucasemap_close(csm); return NULL; }
    const int32_t len = upper
        ? ucasemap_utf8ToUpper(csm, (char *)out, capacity, (const char *)src, src_len, &status)
        : ucasemap_utf8ToLower(csm, (char *)out, capacity, (const char *)src, src_len, &status);
    ucasemap_close(csm);
    if (U_FAILURE(status)) { free(out); return NULL; }

    char *result = copy_bytes(out, len);
    free(out);
    if (result != NULL) *out_len = len;
    return result;
}

// Returns 0 on success and writes -1, 0 or 1 to *order. Returns -1 on error.
int lou_icu_collate(
    const uint8_t *left, int32_t left_len,
    const uint8_t *right, int32_t right_len,
    const char *locale, int sensitivity, int numeric, int ignore_punctuation,
    int32_t *order
) {
    if (left_len < 0 || right_len < 0 || order == NULL) return -1;
    const char *locale_name = (locale == NULL) ? "" : locale;

    UErrorCode status = U_ZERO_ERROR;
    UCollator *coll = ucol_open(locale_name, &status);
    if (U_FAILURE(status) || coll == NULL) return -1;

    if (sensitivity >= 0 && sensitivity <= 3) {
        UColAttributeValue strength = UCOL_TERTIARY;
        if (sensitivity == 0) strength = UCOL_PRIMARY;
        else if (sensitivity == 1) strength = UCOL_SECONDARY;
        else if (sensitivity == 2) {
            // "case": distinguish case but ignore accents.
            strength = UCOL_PRIMARY;
            ucol_setAttribute(coll, UCOL_CASE_LEVEL, UCOL_ON, &status);
        }
        ucol_setAttribute(coll, UCOL_STRENGTH, strength, &status);
    }
    if (numeric) ucol_setAttribute(coll, UCOL_NUMERIC_COLLATION, UCOL_ON, &status);
    if (ignore_punctuation) ucol_setAttribute(coll, UCOL_ALTERNATE_HANDLING, UCOL_SHIFTED, &status);
    if (U_FAILURE(status)) { ucol_close(coll); return -1; }

    const UCollationResult result = ucol_strcollUTF8(
        coll, (const char *)left, left_len, (const char *)right, right_len, &status);
    ucol_close(coll);
    if (U_FAILURE(status)) return -1;

    *order = (result == UCOL_LESS) ? -1 : (result == UCOL_GREATER) ? 1 : 0;
    return 0;
}

void lou_icu_free(char *ptr) { free(ptr); }
