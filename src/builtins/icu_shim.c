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

// === Intl formatters ===
//
// The opaque handles below own ICU formatter instances. Formatting writes the
// full string plus field positions (UTF-16 code-unit indices) into a
// lou_icu_result, which Zig copies and frees with lou_icu_result_free.

#include <unicode/udat.h>
#include <unicode/udatpg.h>
#include <unicode/ucal.h>
#include <unicode/uloc.h>
#include <unicode/unumberformatter.h>
#include <unicode/uformattednumber.h>
#include <unicode/ufieldpositer.h>
#include <unicode/ureldatefmt.h>
#include <unicode/ulistformatter.h>
#include <unicode/uformattedvalue.h>
#include <unicode/ucurr.h>
#include <unicode/udateintervalformat.h>

typedef struct lou_icu_formatter {
    int32_t kind; // 0 = number, 1 = date, 2 = relative date, 3 = list, 4 = date interval
    union {
        UNumberFormatter *number;
        UDateFormat *date;
        URelativeDateTimeFormatter *relative;
        UListFormatter *list;
        UDateIntervalFormat *interval;
    } u;
} lou_icu_formatter;

typedef struct lou_icu_result {
    char *text;
    int32_t text_len;
    int32_t *types;
    int32_t *starts;
    int32_t *ends;
    int32_t count;
} lou_icu_result;

static UChar *utf8_to_uchar(const char *src, int32_t src_len, int32_t *out_len, UErrorCode *status) {
    if (src == NULL) src = "";
    if (src_len < 0) src_len = (int32_t)strlen(src);
    const int32_t cap = src_len + 1;
    UChar *out = (UChar *)malloc((size_t)cap * sizeof(UChar));
    if (out == NULL) { *status = U_MEMORY_ALLOCATION_ERROR; return NULL; }
    int32_t len = 0;
    u_strFromUTF8(out, cap, &len, src, src_len, status);
    if (U_FAILURE(*status)) { free(out); return NULL; }
    *out_len = len;
    return out;
}

static char *uchar_to_utf8(const UChar *src, int32_t src_len, int32_t *out_len, UErrorCode *status) {
    const int32_t cap = src_len * 4 + 1;
    char *out = (char *)malloc((size_t)cap);
    if (out == NULL) { *status = U_MEMORY_ALLOCATION_ERROR; return NULL; }
    int32_t len = 0;
    u_strToUTF8(out, cap, &len, src, src_len, status);
    if (U_FAILURE(*status)) { free(out); return NULL; }
    out[len] = 0;
    *out_len = len;
    return out;
}

static lou_icu_result *make_result(const UChar *text, int32_t text_len,
                                   UFieldPositionIterator *fpi, UErrorCode *status) {
    lou_icu_result *result = (lou_icu_result *)calloc(1, sizeof(lou_icu_result));
    if (result == NULL) { *status = U_MEMORY_ALLOCATION_ERROR; return NULL; }

    result->text = uchar_to_utf8(text, text_len, &result->text_len, status);
    if (U_FAILURE(*status)) { free(result); return NULL; }

    if (fpi != NULL) {
        int32_t types[128];
        int32_t starts[128];
        int32_t ends[128];
        int32_t count = 0;
        int32_t type;
        while (count < 128 &&
               (type = ufieldpositer_next(fpi, &starts[count], &ends[count])) >= 0) {
            types[count] = type;
            count++;
        }
        if (count > 0) {
            result->types = (int32_t *)malloc((size_t)count * sizeof(int32_t));
            result->starts = (int32_t *)malloc((size_t)count * sizeof(int32_t));
            result->ends = (int32_t *)malloc((size_t)count * sizeof(int32_t));
            if (result->types == NULL || result->starts == NULL || result->ends == NULL) {
                if (result->types) free(result->types);
                if (result->starts) free(result->starts);
                if (result->ends) free(result->ends);
                free(result->text);
                free(result);
                *status = U_MEMORY_ALLOCATION_ERROR;
                return NULL;
            }
            memcpy(result->types, types, (size_t)count * sizeof(int32_t));
            memcpy(result->starts, starts, (size_t)count * sizeof(int32_t));
            memcpy(result->ends, ends, (size_t)count * sizeof(int32_t));
            result->count = count;
        }
    }
    return result;
}

void lou_icu_result_free(lou_icu_result *result) {
    if (result == NULL) return;
    free(result->text);
    free(result->types);
    free(result->starts);
    free(result->ends);
    free(result);
}

lou_icu_formatter *lou_icu_number_open(const char *locale, const char *skeleton, int32_t *status) {
    if (status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    int32_t sk_len = 0;
    UChar *sk = utf8_to_uchar(skeleton, -1, &sk_len, &ec);
    if (sk == NULL) { *status = (int32_t)ec; return NULL; }
    UNumberFormatter *f = unumf_openForSkeletonAndLocale(sk, sk_len, locale == NULL ? "" : locale, &ec);
    free(sk);
    if (f == NULL || U_FAILURE(ec)) {
        if (f != NULL) unumf_close(f);
        *status = (int32_t)ec;
        return NULL;
    }
    lou_icu_formatter *handle = (lou_icu_formatter *)calloc(1, sizeof(lou_icu_formatter));
    if (handle == NULL) { unumf_close(f); *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; return NULL; }
    handle->kind = 0;
    handle->u.number = f;
    *status = (int32_t)U_ZERO_ERROR;
    return handle;
}

lou_icu_result *lou_icu_number_format(lou_icu_formatter *handle, double value, int32_t *status) {
    if (handle == NULL || handle->kind != 0 || status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    UFormattedNumber *formatted = unumf_openResult(&ec);
    if (formatted == NULL || U_FAILURE(ec)) { *status = (int32_t)ec; return NULL; }
    unumf_formatDouble(handle->u.number, value, formatted, &ec);
    if (U_FAILURE(ec)) { unumf_closeResult(formatted); *status = (int32_t)ec; return NULL; }

    int32_t len = unumf_resultToString(formatted, NULL, 0, &ec);
    if (ec != U_BUFFER_OVERFLOW_ERROR && U_FAILURE(ec)) {
        unumf_closeResult(formatted); *status = (int32_t)ec; return NULL;
    }
    ec = U_ZERO_ERROR;
    UChar *text = (UChar *)malloc(((size_t)len + 1) * sizeof(UChar));
    if (text == NULL) { unumf_closeResult(formatted); *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; return NULL; }
    unumf_resultToString(formatted, text, len + 1, &ec);
    if (U_FAILURE(ec)) {
        free(text); unumf_closeResult(formatted); *status = (int32_t)ec; return NULL;
    }

    UFieldPositionIterator *fpi = ufieldpositer_open(&ec);
    if (fpi != NULL && !U_FAILURE(ec)) {
        unumf_resultGetAllFieldPositions(formatted, fpi, &ec);
    }
    lou_icu_result *result = make_result(text, len, fpi, &ec);
    if (fpi != NULL) ufieldpositer_close(fpi);
    free(text);
    unumf_closeResult(formatted);
    if (result == NULL) { *status = (int32_t)(U_FAILURE(ec) ? ec : U_MEMORY_ALLOCATION_ERROR); return NULL; }
    *status = (int32_t)U_ZERO_ERROR;
    return result;
}

void lou_icu_formatter_close(lou_icu_formatter *handle) {
    if (handle == NULL) return;
    if (handle->kind == 0) {
        if (handle->u.number != NULL) unumf_close(handle->u.number);
    } else if (handle->kind == 1) {
        if (handle->u.date != NULL) udat_close(handle->u.date);
    } else if (handle->kind == 2) {
        if (handle->u.relative != NULL) ureldatefmt_close(handle->u.relative);
    } else if (handle->kind == 3) {
        if (handle->u.list != NULL) ulistfmt_close(handle->u.list);
    } else if (handle->kind == 4) {
        if (handle->u.interval != NULL) udtitvfmt_close(handle->u.interval);
    }
    free(handle);
}

lou_icu_formatter *lou_icu_date_open(const char *locale, const char *timezone,
                                     const char *skeleton, int32_t date_style,
                                     int32_t time_style, int32_t *status) {
    if (status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    int32_t tz_len = 0;
    UChar *tz = NULL;
    if (timezone != NULL && timezone[0] != 0) {
        tz = utf8_to_uchar(timezone, -1, &tz_len, &ec);
        if (tz == NULL) { *status = (int32_t)ec; return NULL; }
    }

    UDateFormat *df = NULL;
    const char *loc = locale == NULL ? "" : locale;
    if (date_style >= 0 || time_style >= 0) {
        // udat_open takes (timeStyle, dateStyle, ...) — mind the order.
        df = udat_open((UDateFormatStyle)(time_style >= 0 ? time_style : UDAT_NONE),
                       (UDateFormatStyle)(date_style >= 0 ? date_style : UDAT_NONE),
                       loc, tz, tz_len, NULL, 0, &ec);
    } else {
        int32_t sk_len = 0;
        UChar *sk = utf8_to_uchar(skeleton == NULL ? "yMd" : skeleton, -1, &sk_len, &ec);
        if (sk == NULL) { free(tz); *status = (int32_t)ec; return NULL; }
        UDateTimePatternGenerator *pg = udatpg_open(loc, &ec);
        if (pg == NULL || U_FAILURE(ec)) {
            free(sk); free(tz); *status = (int32_t)ec; return NULL;
        }
        int32_t pat_len = udatpg_getBestPattern(pg, sk, sk_len, NULL, 0, &ec);
        if (ec != U_BUFFER_OVERFLOW_ERROR && U_FAILURE(ec)) {
            udatpg_close(pg); free(sk); free(tz); *status = (int32_t)ec; return NULL;
        }
        ec = U_ZERO_ERROR;
        UChar *pattern = (UChar *)malloc(((size_t)pat_len + 1) * sizeof(UChar));
        if (pattern == NULL) {
            udatpg_close(pg); free(sk); free(tz); *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; return NULL;
        }
        udatpg_getBestPattern(pg, sk, sk_len, pattern, pat_len + 1, &ec);
        udatpg_close(pg);
        free(sk);
        if (U_FAILURE(ec)) {
            free(pattern); free(tz); *status = (int32_t)ec; return NULL;
        }
        // udat_open ignores the pattern argument unless a style is
        // UDAT_NONE (and even then not reliably); apply it explicitly.
        df = udat_open(UDAT_MEDIUM, UDAT_MEDIUM, loc, tz, tz_len, NULL, 0, &ec);
        if (df != NULL && U_SUCCESS(ec)) {
            udat_applyPattern(df, 0, pattern, pat_len);
        }
        free(pattern);
    }
    free(tz);
    if (df == NULL || U_FAILURE(ec)) {
        if (df != NULL) udat_close(df);
        *status = (int32_t)ec;
        return NULL;
    }
    lou_icu_formatter *handle = (lou_icu_formatter *)calloc(1, sizeof(lou_icu_formatter));
    if (handle == NULL) { udat_close(df); *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; return NULL; }
    handle->kind = 1;
    handle->u.date = df;
    *status = (int32_t)U_ZERO_ERROR;
    return handle;
}

lou_icu_result *lou_icu_date_format(lou_icu_formatter *handle, double epoch_ms, int32_t *status) {
    if (handle == NULL || handle->kind != 1 || status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    UFieldPositionIterator *fpi = ufieldpositer_open(&ec);
    if (fpi == NULL || U_FAILURE(ec)) { *status = (int32_t)ec; return NULL; }

    int32_t len = udat_formatForFields(handle->u.date, (UDate)epoch_ms, NULL, 0, fpi, &ec);
    if (ec != U_BUFFER_OVERFLOW_ERROR && U_FAILURE(ec)) {
        ufieldpositer_close(fpi); *status = (int32_t)ec; return NULL;
    }
    ec = U_ZERO_ERROR;
    UChar *text = (UChar *)malloc(((size_t)len + 1) * sizeof(UChar));
    if (text == NULL) {
        ufieldpositer_close(fpi); *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; return NULL;
    }
    // Recreate the iterator because the sizing pass consumed it.
    ufieldpositer_close(fpi);
    fpi = ufieldpositer_open(&ec);
    if (fpi == NULL || U_FAILURE(ec)) {
        free(text); *status = (int32_t)ec; return NULL;
    }
    udat_formatForFields(handle->u.date, (UDate)epoch_ms, text, len + 1, fpi, &ec);
    if (U_FAILURE(ec)) {
        free(text); ufieldpositer_close(fpi); *status = (int32_t)ec; return NULL;
    }
    lou_icu_result *result = make_result(text, len, fpi, &ec);
    free(text);
    ufieldpositer_close(fpi);
    if (result == NULL) { *status = (int32_t)(U_FAILURE(ec) ? ec : U_MEMORY_ALLOCATION_ERROR); return NULL; }
    *status = (int32_t)U_ZERO_ERROR;
    return result;
}

// Strip an ICU date pattern down to a skeleton (field letters with
// their repetition counts; literals and quoted text dropped), so a
// style-based pattern can feed UDateIntervalFormat, which only
// accepts skeletons.
static UChar *pattern_to_skeleton(const UChar *pattern, int32_t pat_len, int32_t *out_len, UErrorCode *status) {
    UChar *out = (UChar *)malloc(((size_t)pat_len + 1) * sizeof(UChar));
    if (out == NULL) { *status = U_MEMORY_ALLOCATION_ERROR; return NULL; }
    int32_t n = 0;
    UBool in_quote = 0;
    for (int32_t i = 0; i < pat_len; i++) {
        UChar c = pattern[i];
        if (c == '\'') {
            if (in_quote && i + 1 < pat_len && pattern[i + 1] == '\'') { i++; continue; }
            in_quote = !in_quote;
            continue;
        }
        if (in_quote) continue;
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) out[n++] = c;
    }
    *out_len = n;
    return out;
}

lou_icu_formatter *lou_icu_date_interval_open(const char *locale, const char *timezone,
                                              const char *skeleton, int32_t date_style,
                                              int32_t time_style, int32_t *status) {
    if (status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    int32_t tz_len = 0;
    UChar *tz = NULL;
    if (timezone != NULL && timezone[0] != 0) {
        tz = utf8_to_uchar(timezone, -1, &tz_len, &ec);
        if (tz == NULL) { *status = (int32_t)ec; return NULL; }
    }
    const char *loc = locale == NULL ? "" : locale;
    UChar *sk = NULL;
    int32_t sk_len = 0;
    if (date_style >= 0 || time_style >= 0) {
        UDateFormat *df = udat_open((UDateFormatStyle)(time_style >= 0 ? time_style : UDAT_NONE),
                                    (UDateFormatStyle)(date_style >= 0 ? date_style : UDAT_NONE),
                                    loc, tz, tz_len, NULL, 0, &ec);
        if (df == NULL || U_FAILURE(ec)) {
            free(tz);
            *status = (int32_t)ec;
            return NULL;
        }
        int32_t pat_len_calc = udat_toPattern(df, 0, NULL, 0, &ec);
        if (ec != U_BUFFER_OVERFLOW_ERROR && U_FAILURE(ec)) { udat_close(df); free(tz); *status = (int32_t)ec; return NULL; }
        ec = U_ZERO_ERROR;
        UChar *pattern = (UChar *)malloc(((size_t)pat_len_calc + 1) * sizeof(UChar));
        if (pattern == NULL) { udat_close(df); free(tz); *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; return NULL; }
        int32_t pat_len = udat_toPattern(df, 0, pattern, pat_len_calc + 1, &ec);
        udat_close(df);
        if (U_FAILURE(ec)) { free(pattern); free(tz); *status = (int32_t)ec; return NULL; }
        sk = pattern_to_skeleton(pattern, pat_len, &sk_len, &ec);
        free(pattern);
        if (sk == NULL) { free(tz); *status = (int32_t)ec; return NULL; }
    } else {
        sk = utf8_to_uchar(skeleton == NULL ? "yMd" : skeleton, -1, &sk_len, &ec);
        if (sk == NULL) { free(tz); *status = (int32_t)ec; return NULL; }
    }
    UDateIntervalFormat *f = udtitvfmt_open(loc, sk, sk_len, tz, tz_len, &ec);
    free(sk);
    free(tz);
    if (f == NULL || U_FAILURE(ec)) {
        if (f != NULL) udtitvfmt_close(f);
        *status = (int32_t)ec;
        return NULL;
    }
    lou_icu_formatter *handle = (lou_icu_formatter *)calloc(1, sizeof(lou_icu_formatter));
    if (handle == NULL) { udtitvfmt_close(f); *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; return NULL; }
    handle->kind = 4;
    handle->u.interval = f;
    *status = (int32_t)U_ZERO_ERROR;
    return handle;
}

// Field types are UDAT_* date field codes (UFIELD_CATEGORY_DATE only,
// so interval-span markers are excluded) with UChar offsets into text.
lou_icu_result *lou_icu_date_interval_format(lou_icu_formatter *handle, double from_ms, double to_ms, int32_t *status) {
    if (handle == NULL || handle->kind != 4 || status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    UFormattedDateInterval *uresult = udtitvfmt_openResult(&ec);
    if (uresult == NULL || U_FAILURE(ec)) { *status = (int32_t)ec; return NULL; }
    udtitvfmt_formatToResult(handle->u.interval, (UDate)from_ms, (UDate)to_ms, uresult, &ec);
    lou_icu_result *result = NULL;
    UConstrainedFieldPosition *ucfpos = NULL;
    if (!U_FAILURE(ec)) {
        const UFormattedValue *fv = udtitvfmt_resultAsValue(uresult, &ec);
        if (fv != NULL && !U_FAILURE(ec)) {
            int32_t len = 0;
            const UChar *text = ufmtval_getString(fv, &len, &ec);
            if (text != NULL && !U_FAILURE(ec)) {
                result = (lou_icu_result *)calloc(1, sizeof(lou_icu_result));
                if (result != NULL) {
                    result->text = uchar_to_utf8(text, len, &result->text_len, &ec);
                }
                if (result != NULL && !U_FAILURE(ec)) {
                    ucfpos = ucfpos_open(&ec);
                    if (ucfpos != NULL && !U_FAILURE(ec)) {
                        ucfpos_constrainCategory(ucfpos, UFIELD_CATEGORY_DATE, &ec);
                        int32_t types[128];
                        int32_t starts[128];
                        int32_t ends[128];
                        int32_t n = 0;
                        while (n < 128 && !U_FAILURE(ec) && ufmtval_nextPosition(fv, ucfpos, &ec)) {
                            types[n] = ucfpos_getField(ucfpos, &ec);
                            ucfpos_getIndexes(ucfpos, &starts[n], &ends[n], &ec);
                            if (U_FAILURE(ec)) break;
                            n++;
                        }
                        if (!U_FAILURE(ec) && n > 0) {
                            result->types = (int32_t *)malloc((size_t)n * sizeof(int32_t));
                            result->starts = (int32_t *)malloc((size_t)n * sizeof(int32_t));
                            result->ends = (int32_t *)malloc((size_t)n * sizeof(int32_t));
                            if (result->types != NULL && result->starts != NULL && result->ends != NULL) {
                                memcpy(result->types, types, (size_t)n * sizeof(int32_t));
                                memcpy(result->starts, starts, (size_t)n * sizeof(int32_t));
                                memcpy(result->ends, ends, (size_t)n * sizeof(int32_t));
                                result->count = n;
                            } else {
                                ec = U_MEMORY_ALLOCATION_ERROR;
                            }
                        }
                    }
                }
            }
        }
    }
    if (ucfpos != NULL) ucfpos_close(ucfpos);
    udtitvfmt_closeResult(uresult);
    if (result == NULL || U_FAILURE(ec)) {
        if (result != NULL) lou_icu_result_free(result);
        *status = (int32_t)(U_FAILURE(ec) ? ec : U_MEMORY_ALLOCATION_ERROR);
        return NULL;
    }
    *status = (int32_t)U_ZERO_ERROR;
    return result;
}

int32_t lou_icu_timezone_offset(const char *timezone, double epoch_ms, int32_t *status) {
    if (status == NULL) return 0;
    UErrorCode ec = U_ZERO_ERROR;
    int32_t tz_len = 0;
    UChar *tz = utf8_to_uchar(timezone, -1, &tz_len, &ec);
    if (tz == NULL) { *status = (int32_t)ec; return 0; }
    UCalendar *cal = ucal_open(tz, tz_len, "", UCAL_DEFAULT, &ec);
    free(tz);
    if (cal == NULL || U_FAILURE(ec)) {
        if (cal != NULL) ucal_close(cal);
        *status = (int32_t)ec;
        return 0;
    }
    ucal_setMillis(cal, (UDate)epoch_ms, &ec);
    if (U_FAILURE(ec)) { ucal_close(cal); *status = (int32_t)ec; return 0; }
    const int32_t zone_ms = ucal_get(cal, UCAL_ZONE_OFFSET, &ec);
    const int32_t dst_ms = ucal_get(cal, UCAL_DST_OFFSET, &ec);
    ucal_close(cal);
    if (U_FAILURE(ec)) { *status = (int32_t)ec; return 0; }
    *status = (int32_t)U_ZERO_ERROR;
    return (zone_ms + dst_ms) / 60000;
}

char *lou_icu_timezone_name(const char *timezone, double epoch_ms, int32_t *out_len, int32_t *status) {
    if (out_len == NULL || status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    int32_t tz_len = 0;
    UChar *tz = utf8_to_uchar(timezone, -1, &tz_len, &ec);
    if (tz == NULL) { *status = (int32_t)ec; return NULL; }
    UCalendar *cal = ucal_open(tz, tz_len, "", UCAL_DEFAULT, &ec);
    free(tz);
    if (cal == NULL || U_FAILURE(ec)) {
        if (cal != NULL) ucal_close(cal);
        *status = (int32_t)ec;
        return NULL;
    }
    ucal_setMillis(cal, (UDate)epoch_ms, &ec);
    const UBool daylight = ucal_inDaylightTime(cal, &ec);
    if (U_FAILURE(ec)) { ucal_close(cal); *status = (int32_t)ec; return NULL; }
    UChar buf[256];
    int32_t len = ucal_getTimeZoneDisplayName(
        cal, daylight ? UCAL_DST : UCAL_STANDARD, "", buf, 256, &ec);
    ucal_close(cal);
    if (U_FAILURE(ec)) { *status = (int32_t)ec; return NULL; }
    char *result = uchar_to_utf8(buf, len, out_len, &ec);
    *status = (int32_t)ec;
    return result;
}

char *lou_icu_default_timezone(int32_t *out_len, int32_t *status) {
    if (out_len == NULL || status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    UChar buf[256];
    int32_t len = ucal_getDefaultTimeZone(buf, 256, &ec);
    if (U_FAILURE(ec)) { *status = (int32_t)ec; return NULL; }
    char *result = uchar_to_utf8(buf, len, out_len, &ec);
    *status = (int32_t)ec;
    return result;
}

char *lou_icu_canonicalize_locale(const char *locale, int32_t *out_len, int32_t *status) {
    if (out_len == NULL || status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    char out[256];
    int32_t len = uloc_toLanguageTag(locale == NULL ? "" : locale, out, 256, 1, &ec);
    if (U_FAILURE(ec)) { *status = (int32_t)ec; return NULL; }
    char *result = copy_bytes((const uint8_t *)out, len);
    if (result == NULL) { *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; return NULL; }
    *out_len = len;
    *status = (int32_t)U_ZERO_ERROR;
    return result;
}

// --- System-default time zone (used by Date local-time getters/setters) ---

// Process-wide calendar in the system default zone. Lou is single-agent:
// the event loop and embedders share one thread, so no locking is needed.
static UCalendar *lou_local_calendar(void) {
    static UCalendar *cal = NULL;
    if (cal != NULL) return cal;
    UErrorCode status = U_ZERO_ERROR;
    cal = ucal_open(NULL, -1, "", UCAL_DEFAULT, &status);
    if (U_FAILURE(status)) {
        cal = NULL;
        return NULL;
    }
    return cal;
}

// Offset of local time from UTC, in milliseconds (east positive), at an
// instant. Returns 1 on success and writes *out_ms (and *out_is_dst when
// non-NULL); returns 0 when ICU has no usable time zone.
int lou_tz_offset_ms(int64_t epoch_ms, int64_t *out_ms, int *out_is_dst) {
    if (out_ms == NULL) return 0;
    UCalendar *cal = lou_local_calendar();
    if (cal == NULL) return 0;
    UErrorCode status = U_ZERO_ERROR;
    ucal_setMillis(cal, (UDate)epoch_ms, &status);
    if (U_FAILURE(status)) return 0;
    int32_t zone = ucal_get(cal, UCAL_ZONE_OFFSET, &status);
    int32_t dst = ucal_get(cal, UCAL_DST_OFFSET, &status);
    if (U_FAILURE(status)) return 0;
    *out_ms = (int64_t)zone + (int64_t)dst;
    if (out_is_dst != NULL) *out_is_dst = (dst != 0) ? 1 : 0;
    return 1;
}

// Localized display name ("Central Standard Time", ...) of the system zone
// at an instant, as malloc'd UTF-8. Caller frees with free().
char *lou_tz_display_name(int64_t epoch_ms, int32_t *out_len) {
    if (out_len == NULL) return NULL;
    UCalendar *cal = lou_local_calendar();
    if (cal == NULL) return NULL;
    UErrorCode status = U_ZERO_ERROR;
    ucal_setMillis(cal, (UDate)epoch_ms, &status);
    if (U_FAILURE(status)) return NULL;
    int32_t dst = ucal_get(cal, UCAL_DST_OFFSET, &status);
    if (U_FAILURE(status)) return NULL;
    UChar buf[128];
    int32_t len = ucal_getTimeZoneDisplayName(cal, (dst != 0) ? UCAL_DST : UCAL_STANDARD, "en", buf, 128, &status);
    if (U_FAILURE(status) || len <= 0) return NULL;
    if (len > 128) len = 128;
    return uchar_to_utf8(buf, len, out_len, &status);
}

// --- Intl.RelativeTimeFormat / ListFormat / DisplayNames / Locale ---

static lou_icu_formatter *wrap_formatter(int32_t kind, void *ptr, int32_t *status) {
    lou_icu_formatter *handle = (lou_icu_formatter *)calloc(1, sizeof(lou_icu_formatter));
    if (handle == NULL) { *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; return NULL; }
    handle->kind = kind;
    if (kind == 2) handle->u.relative = (URelativeDateTimeFormatter *)ptr;
    if (kind == 3) handle->u.list = (UListFormatter *)ptr;
    *status = (int32_t)U_ZERO_ERROR;
    return handle;
}

// style: 0 = long, 1 = short, 2 = narrow.
lou_icu_formatter *lou_icu_relative_open(const char *locale, int32_t style, int32_t *status) {
    if (status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    UDateRelativeDateTimeFormatterStyle width = UDAT_STYLE_LONG;
    if (style == 1) width = UDAT_STYLE_SHORT;
    if (style == 2) width = UDAT_STYLE_NARROW;
    URelativeDateTimeFormatter *f = ureldatefmt_open(locale == NULL ? "" : locale, NULL, width, UDISPCTX_CAPITALIZATION_NONE, &ec);
    if (f == NULL || U_FAILURE(ec)) {
        if (f != NULL) ureldatefmt_close(f);
        *status = (int32_t)ec;
        return NULL;
    }
    return wrap_formatter(2, f, status);
}

// unit: 0 year, 1 quarter, 2 month, 3 week, 4 day, 5 hour, 6 minute, 7 second.
// numeric_auto != 0 uses absolute forms ("yesterday"); 0 forces numeric.
char *lou_icu_relative_format(lou_icu_formatter *handle, double value, int32_t unit,
                              int32_t numeric_auto, int32_t *out_len, int32_t *status) {
    if (handle == NULL || handle->kind != 2 || out_len == NULL || status == NULL) return NULL;
    static const URelativeDateTimeUnit units[] = {
        UDAT_REL_UNIT_YEAR, UDAT_REL_UNIT_QUARTER, UDAT_REL_UNIT_MONTH, UDAT_REL_UNIT_WEEK,
        UDAT_REL_UNIT_DAY, UDAT_REL_UNIT_HOUR, UDAT_REL_UNIT_MINUTE, UDAT_REL_UNIT_SECOND,
    };
    if (unit < 0 || unit > 7) { *status = (int32_t)U_ILLEGAL_ARGUMENT_ERROR; return NULL; }
    UErrorCode ec = U_ZERO_ERROR;
    UChar buf[256];
    int32_t len;
    if (numeric_auto != 0) {
        len = ureldatefmt_format(handle->u.relative, value, units[unit], buf, 256, &ec);
    } else {
        len = ureldatefmt_formatNumeric(handle->u.relative, value, units[unit], buf, 256, &ec);
    }
    if (U_FAILURE(ec)) { *status = (int32_t)ec; return NULL; }
    if (len > 256) len = 256;
    return uchar_to_utf8(buf, len, out_len, &ec);
}

// type: 0 conjunction, 1 disjunction, 2 unit. width: 0 wide, 1 short, 2 narrow.
lou_icu_formatter *lou_icu_list_open(const char *locale, int32_t type, int32_t width, int32_t *status) {
    if (status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    UListFormatterType t = ULISTFMT_TYPE_AND;
    if (type == 1) t = ULISTFMT_TYPE_OR;
    if (type == 2) t = ULISTFMT_TYPE_UNITS;
    UListFormatterWidth w = ULISTFMT_WIDTH_WIDE;
    if (width == 1) w = ULISTFMT_WIDTH_SHORT;
    if (width == 2) w = ULISTFMT_WIDTH_NARROW;
    UListFormatter *f = ulistfmt_openForType(locale == NULL ? "" : locale, t, w, &ec);
    if (f == NULL || U_FAILURE(ec)) {
        if (f != NULL) ulistfmt_close(f);
        *status = (int32_t)ec;
        return NULL;
    }
    return wrap_formatter(3, f, status);
}

char *lou_icu_list_format(lou_icu_formatter *handle, const char *const *items,
                          const int32_t *lens, int32_t count,
                          int32_t *out_len, int32_t *status) {
    if (handle == NULL || handle->kind != 3 || out_len == NULL || status == NULL || count < 0) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    const UChar **strs = NULL;
    int32_t *slens = NULL;
    char *result = NULL;
    if (count > 0) {
        strs = (const UChar **)calloc((size_t)count, sizeof(UChar *));
        slens = (int32_t *)calloc((size_t)count, sizeof(int32_t));
        if (strs == NULL || slens == NULL) { *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; goto done; }
        int32_t total = 0;
        for (int32_t i = 0; i < count; i++) {
            strs[i] = utf8_to_uchar(items[i], lens[i], &slens[i], &ec);
            if (strs[i] == NULL) { *status = (int32_t)ec; goto done; }
            total += slens[i];
        }
        (void)total;
    }
    {
        UChar buf[1024];
        int32_t cap = 1024;
        int32_t len = ulistfmt_format(handle->u.list, strs, slens, count, buf, cap, &ec);
        if (ec == U_BUFFER_OVERFLOW_ERROR && len > cap) {
            UChar *big = (UChar *)malloc(((size_t)len + 1) * sizeof(UChar));
            if (big == NULL) { *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; goto done; }
            ec = U_ZERO_ERROR;
            len = ulistfmt_format(handle->u.list, strs, slens, count, big, len + 1, &ec);
            if (U_FAILURE(ec)) { free(big); *status = (int32_t)ec; goto done; }
            result = uchar_to_utf8(big, len, out_len, &ec);
            free(big);
            if (result == NULL) { *status = (int32_t)ec; goto done; }
        } else if (U_FAILURE(ec)) {
            *status = (int32_t)ec;
            goto done;
        } else {
            result = uchar_to_utf8(buf, len, out_len, &ec);
            if (result == NULL) { *status = (int32_t)ec; goto done; }
        }
    }
    *status = (int32_t)U_ZERO_ERROR;
done:
    if (strs != NULL) {
        for (int32_t i = 0; i < count; i++) free((void *)strs[i]);
        free(strs);
    }
    free(slens);
    return result;
}

// Parts variant of lou_icu_list_format: types are UListFormatterField
// values (0 = literal, 1 = element) with UChar offsets into text.
lou_icu_result *lou_icu_list_format_parts(lou_icu_formatter *handle, const char *const *items,
                                          const int32_t *lens, int32_t count,
                                          int32_t *status) {
    if (handle == NULL || handle->kind != 3 || status == NULL || count < 0) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    const UChar **strs = NULL;
    int32_t *slens = NULL;
    lou_icu_result *result = NULL;
    UFormattedList *uresult = NULL;
    UConstrainedFieldPosition *ucfpos = NULL;
    if (count > 0) {
        strs = (const UChar **)calloc((size_t)count, sizeof(UChar *));
        slens = (int32_t *)calloc((size_t)count, sizeof(int32_t));
        if (strs == NULL || slens == NULL) { *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; goto done; }
        for (int32_t i = 0; i < count; i++) {
            strs[i] = utf8_to_uchar(items[i], lens[i], &slens[i], &ec);
            if (strs[i] == NULL) { *status = (int32_t)ec; goto done; }
        }
    }
    uresult = ulistfmt_openResult(&ec);
    if (uresult == NULL || U_FAILURE(ec)) { *status = (int32_t)ec; goto done; }
    ulistfmt_formatStringsToResult(handle->u.list, strs, slens, count, uresult, &ec);
    if (U_FAILURE(ec)) { *status = (int32_t)ec; goto done; }
    {
        const UFormattedValue *fv = ulistfmt_resultAsValue(uresult, &ec);
        if (fv == NULL || U_FAILURE(ec)) { *status = (int32_t)ec; goto done; }
        int32_t len = 0;
        const UChar *text = ufmtval_getString(fv, &len, &ec);
        if (text == NULL || U_FAILURE(ec)) { *status = (int32_t)ec; goto done; }
        result = (lou_icu_result *)calloc(1, sizeof(lou_icu_result));
        if (result == NULL) { *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; goto done; }
        result->text = uchar_to_utf8(text, len, &result->text_len, &ec);
        if (result->text == NULL) { *status = (int32_t)ec; goto done; }
        ucfpos = ucfpos_open(&ec);
        if (ucfpos == NULL || U_FAILURE(ec)) { *status = (int32_t)ec; goto done; }
        ucfpos_constrainCategory(ucfpos, UFIELD_CATEGORY_LIST_SPAN, &ec);
        if (U_FAILURE(ec)) { *status = (int32_t)ec; goto done; }
        int32_t types[128];
        int32_t starts[128];
        int32_t ends[128];
        int32_t n = 0;
        while (n < 128 && ufmtval_nextPosition(fv, ucfpos, &ec)) {
            types[n] = ucfpos_getField(ucfpos, &ec);
            ucfpos_getIndexes(ucfpos, &starts[n], &ends[n], &ec);
            if (U_FAILURE(ec)) { *status = (int32_t)ec; goto done; }
            n++;
        }
        if (U_FAILURE(ec)) { *status = (int32_t)ec; goto done; }
        if (n > 0) {
            result->types = (int32_t *)malloc((size_t)n * sizeof(int32_t));
            result->starts = (int32_t *)malloc((size_t)n * sizeof(int32_t));
            result->ends = (int32_t *)malloc((size_t)n * sizeof(int32_t));
            if (result->types == NULL || result->starts == NULL || result->ends == NULL) {
                *status = (int32_t)U_MEMORY_ALLOCATION_ERROR;
                goto done;
            }
            memcpy(result->types, types, (size_t)n * sizeof(int32_t));
            memcpy(result->starts, starts, (size_t)n * sizeof(int32_t));
            memcpy(result->ends, ends, (size_t)n * sizeof(int32_t));
            result->count = n;
        }
    }
    *status = (int32_t)U_ZERO_ERROR;
done:
    if (ucfpos != NULL) ucfpos_close(ucfpos);
    if (uresult != NULL) ulistfmt_closeResult(uresult);
    if (strs != NULL) {
        for (int32_t i = 0; i < count; i++) free((void *)strs[i]);
        free(strs);
    }
    free(slens);
    if (result != NULL && *status != 0) {
        lou_icu_result_free(result);
        return NULL;
    }
    return result;
}

// kind: 0 region, 1 language, 2 script, 3 currency, 4 full locale name.
char *lou_icu_display_name(const char *code, const char *in_locale, int32_t kind,
                           int32_t *out_len, int32_t *status) {
    if (code == NULL || out_len == NULL || status == NULL) return NULL;
    const char *loc = (in_locale == NULL) ? "" : in_locale;
    UErrorCode ec = U_ZERO_ERROR;
    UChar buf[256];
    int32_t len = 0;
    if (kind == 3) {
        int32_t code_len = 0;
        UChar *code16 = utf8_to_uchar(code, -1, &code_len, &ec);
        if (code16 == NULL) { *status = (int32_t)ec; return NULL; }
        UBool choice = 0;
        int32_t name_len = 0;
        const UChar *name = ucurr_getName(code16, loc, UCURR_LONG_NAME, &choice, &name_len, &ec);
        free(code16);
        if (U_FAILURE(ec) || name == NULL || name_len <= 0) { *status = (int32_t)ec; return NULL; }
        *status = (int32_t)U_ZERO_ERROR;
        return uchar_to_utf8(name, name_len, out_len, &ec);
    } else if (kind == 0 || kind == 2) {
        // uloc_getDisplayCountry/Script take a locale ID whose country /
        // script component is extracted, not a bare code: "und_US".
        char locbuf[80];
        size_t clen = strlen(code);
        if (clen + 5 >= sizeof(locbuf)) { *status = (int32_t)U_ILLEGAL_ARGUMENT_ERROR; return NULL; }
        memcpy(locbuf, "und_", 4);
        memcpy(locbuf + 4, code, clen);
        locbuf[4 + clen] = 0;
        if (kind == 0) {
            len = uloc_getDisplayCountry(locbuf, loc, buf, 256, &ec);
        } else {
            len = uloc_getDisplayScript(locbuf, loc, buf, 256, &ec);
        }
    } else if (kind == 1) {
        len = uloc_getDisplayLanguage(code, loc, buf, 256, &ec);
    } else {
        len = uloc_getDisplayName(code, loc, buf, 256, &ec);
    }
    if (U_FAILURE(ec) || len <= 0) { *status = (int32_t)ec; return NULL; }
    if (len > 256) len = 256;
    *status = (int32_t)U_ZERO_ERROR;
    return uchar_to_utf8(buf, len, out_len, &ec);
}

// Maximize a BCP47 tag with likely subtags ("en" -> "en_Latn_US" as a
// language tag). Returns malloc'd UTF-8; caller frees with free().
char *lou_icu_maximize_locale(const char *locale, int32_t *out_len, int32_t *status) {
    if (locale == NULL || out_len == NULL || status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    // uloc_addLikelySubtags takes an underscore locale ID; convert in/out.
    char id[128];
    size_t id_len = strlen(locale);
    if (id_len >= sizeof(id)) { *status = (int32_t)U_ILLEGAL_ARGUMENT_ERROR; return NULL; }
    for (size_t i = 0; i < id_len; i++) id[i] = (locale[i] == '-') ? '_' : locale[i];
    id[id_len] = 0;
    char buf[256];
    int32_t needed = uloc_addLikelySubtags(id, buf, 256, &ec);
    if (U_FAILURE(ec) || needed <= 0) { *status = (int32_t)ec; return NULL; }
    if (needed >= 256) { *status = (int32_t)U_BUFFER_OVERFLOW_ERROR; return NULL; }
    for (int32_t i = 0; i < needed; i++) {
        if (buf[i] == '_') buf[i] = '-';
    }
    *status = (int32_t)U_ZERO_ERROR;
    *out_len = needed;
    return copy_bytes((const uint8_t *)buf, needed);
}

// Best-fit pattern for a skeleton in a locale, as malloc'd UTF-8.
char *lou_icu_best_pattern(const char *locale, const char *skeleton, int32_t *out_len, int32_t *status) {
    if (skeleton == NULL || out_len == NULL || status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    UDateTimePatternGenerator *pg = udatpg_open(locale == NULL ? "" : locale, &ec);
    if (pg == NULL || U_FAILURE(ec)) { *status = (int32_t)ec; return NULL; }
    int32_t sk_len = 0;
    UChar *sk = utf8_to_uchar(skeleton, -1, &sk_len, &ec);
    if (sk == NULL) { udatpg_close(pg); *status = (int32_t)ec; return NULL; }
    int32_t pat_len = udatpg_getBestPattern(pg, sk, sk_len, NULL, 0, &ec);
    if (ec != U_BUFFER_OVERFLOW_ERROR && U_FAILURE(ec)) {
        udatpg_close(pg); free(sk); *status = (int32_t)ec; return NULL;
    }
    ec = U_ZERO_ERROR;
    UChar *pattern = (UChar *)malloc(((size_t)pat_len + 1) * sizeof(UChar));
    if (pattern == NULL) {
        udatpg_close(pg); free(sk); *status = (int32_t)U_MEMORY_ALLOCATION_ERROR; return NULL;
    }
    udatpg_getBestPattern(pg, sk, sk_len, pattern, pat_len + 1, &ec);
    udatpg_close(pg);
    free(sk);
    if (U_FAILURE(ec)) { free(pattern); *status = (int32_t)ec; return NULL; }
    *status = (int32_t)U_ZERO_ERROR;
    return uchar_to_utf8(pattern, pat_len, out_len, &ec);
}

// Default fraction digits for a currency code ("USD" -> 2, "JPY" -> 0).
int32_t lou_icu_currency_fraction_digits(const char *code) {
    if (code == NULL) return 2;
    UErrorCode ec = U_ZERO_ERROR;
    int32_t len = 0;
    UChar buf[16];
    u_strFromUTF8(buf, 16, &len, code, -1, &ec);
    if (U_FAILURE(ec)) return 2;
    int32_t digits = ucurr_getDefaultFractionDigits(buf, &ec);
    if (U_FAILURE(ec) || digits < 0) return 2;
    return digits;
}

// Plural currency name ("US dollar" / "US dollars") as malloc'd UTF-8.
char *lou_icu_currency_plural_name(const char *code, const char *locale,
                                   const char *plural_count,
                                   int32_t *out_len, int32_t *status) {
    if (code == NULL || plural_count == NULL || out_len == NULL || status == NULL) return NULL;
    UErrorCode ec = U_ZERO_ERROR;
    int32_t code_len = 0;
    UChar code16[16];
    u_strFromUTF8(code16, 16, &code_len, code, -1, &ec);
    if (U_FAILURE(ec)) { *status = (int32_t)ec; return NULL; }
    UBool choice = 0;
    int32_t len = 0;
    const UChar *name = ucurr_getPluralName(code16, locale == NULL ? "" : locale, &choice, plural_count, &len, &ec);
    if (U_FAILURE(ec) || name == NULL || len <= 0) { *status = (int32_t)ec; return NULL; }
    *status = (int32_t)U_ZERO_ERROR;
    return uchar_to_utf8(name, len, out_len, &ec);
}

// Hour cycle implied by a locale's short time pattern:
// 0 = h11 ('K'), 1 = h12 ('h'), 2 = h23 ('H'), 3 = h24 ('k'), -1 = unknown.
int32_t lou_icu_date_hour_cycle(const char *locale) {
    UErrorCode ec = U_ZERO_ERROR;
    UDateFormat *df = udat_open(UDAT_SHORT, UDAT_NONE, locale == NULL ? "" : locale, NULL, -1, NULL, 0, &ec);
    if (df == NULL || U_FAILURE(ec)) return -1;
    UChar buf[256];
    int32_t len = udat_toPattern(df, 0, buf, 256, &ec);
    udat_close(df);
    if (U_FAILURE(ec) || len <= 0) return -1;
    if (len > 256) len = 256;
    int in_quote = 0;
    for (int32_t i = 0; i < len; i++) {
        UChar c = buf[i];
        if (c == '\'') {
            in_quote = !in_quote;
            continue;
        }
        if (in_quote != 0) continue;
        if (c == 'K') return 0;
        if (c == 'h') return 1;
        if (c == 'H') return 2;
        if (c == 'k') return 3;
    }
    return -1;
}
