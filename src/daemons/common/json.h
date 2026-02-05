/* ========================================================================== */
/* json.h — Minimal JSON parser for cosmo-bsd daemons                        */
/* ========================================================================== */
/* Zero-dependency, single-header JSON parser. Handles the subset of JSON     */
/* used by the daemon IPC protocol: objects with string/number values,        */
/* simple nesting. Not a full JSON parser — just enough for daemon comms.     */
/*                                                                            */
/* Cosmopolitan-compatible (POSIX only). No allocations — works in-place.     */
/* ========================================================================== */

#ifndef COSMOBSD_JSON_H
#define COSMOBSD_JSON_H

#include <string.h>
#include <stdlib.h>
#include <stdio.h>

/* Maximum nesting depth */
#define JSON_MAX_DEPTH  16
/* Maximum number of tokens per parse */
#define JSON_MAX_TOKENS 128
/* Maximum key/value string length */
#define JSON_MAX_STR    4096

/* Token types */
enum json_type {
    JSON_NONE = 0,
    JSON_OBJECT,
    JSON_ARRAY,
    JSON_STRING,
    JSON_NUMBER,
    JSON_BOOL,
    JSON_NULL
};

/* A parsed JSON token — points into the original buffer (zero-copy) */
struct json_tok {
    enum json_type  type;
    const char     *start;    /* pointer into source string */
    size_t          len;      /* length of the token value */
    const char     *key;      /* key name (if inside an object) */
    size_t          key_len;  /* key length */
};

/* Parser state */
struct json_parser {
    struct json_tok tokens[JSON_MAX_TOKENS];
    int             count;     /* number of tokens parsed */
    const char     *err;       /* error message or NULL */
};

/* --- Internal helpers ---------------------------------------------------- */

static inline void
json__skip_ws(const char **p)
{
    while (**p == ' ' || **p == '\t' || **p == '\n' || **p == '\r')
        (*p)++;
}

/*
 * json__parse_string — Parse a JSON string, return pointer past closing quote.
 * Sets *start to first char after opening quote, *len to string length.
 */
static inline const char *
json__parse_string(const char *p, const char **start, size_t *len)
{
    if (*p != '"') return NULL;
    p++;  /* skip opening quote */
    *start = p;

    while (*p && *p != '"') {
        if (*p == '\\') {
            p++;  /* skip escaped char */
            if (!*p) return NULL;
        }
        p++;
    }
    if (*p != '"') return NULL;

    *len = (size_t)(p - *start);
    return p + 1;  /* skip closing quote */
}

/* Forward declaration */
static inline const char *
json__parse_value(const char *p, struct json_parser *parser,
                  const char *key, size_t key_len);

static inline const char *
json__parse_object(const char *p, struct json_parser *parser)
{
    p++;  /* skip '{' */
    json__skip_ws(&p);

    if (*p == '}')
        return p + 1;

    while (*p) {
        const char *key;
        size_t key_len;

        json__skip_ws(&p);
        p = json__parse_string(p, &key, &key_len);
        if (!p) { parser->err = "expected string key"; return NULL; }

        json__skip_ws(&p);
        if (*p != ':') { parser->err = "expected ':'"; return NULL; }
        p++;
        json__skip_ws(&p);

        p = json__parse_value(p, parser, key, key_len);
        if (!p) return NULL;

        json__skip_ws(&p);
        if (*p == '}')
            return p + 1;
        if (*p != ',') { parser->err = "expected ',' or '}'"; return NULL; }
        p++;
    }

    parser->err = "unterminated object";
    return NULL;
}

static inline const char *
json__parse_array(const char *p, struct json_parser *parser)
{
    p++;  /* skip '[' */
    json__skip_ws(&p);

    if (*p == ']')
        return p + 1;

    while (*p) {
        json__skip_ws(&p);
        p = json__parse_value(p, parser, NULL, 0);
        if (!p) return NULL;

        json__skip_ws(&p);
        if (*p == ']')
            return p + 1;
        if (*p != ',') { parser->err = "expected ',' or ']'"; return NULL; }
        p++;
    }

    parser->err = "unterminated array";
    return NULL;
}

static inline const char *
json__parse_value(const char *p, struct json_parser *parser,
                  const char *key, size_t key_len)
{
    struct json_tok *tok;

    json__skip_ws(&p);

    if (parser->count >= JSON_MAX_TOKENS) {
        parser->err = "too many tokens";
        return NULL;
    }

    tok = &parser->tokens[parser->count++];
    tok->key = key;
    tok->key_len = key_len;

    switch (*p) {
    case '"':
        tok->type = JSON_STRING;
        p = json__parse_string(p, &tok->start, &tok->len);
        return p;

    case '{':
        tok->type = JSON_OBJECT;
        tok->start = p;
        p = json__parse_object(p, parser);
        if (p) tok->len = (size_t)(p - tok->start);
        return p;

    case '[':
        tok->type = JSON_ARRAY;
        tok->start = p;
        p = json__parse_array(p, parser);
        if (p) tok->len = (size_t)(p - tok->start);
        return p;

    case 't':  /* true */
        if (strncmp(p, "true", 4) == 0) {
            tok->type = JSON_BOOL;
            tok->start = p;
            tok->len = 4;
            return p + 4;
        }
        break;

    case 'f':  /* false */
        if (strncmp(p, "false", 5) == 0) {
            tok->type = JSON_BOOL;
            tok->start = p;
            tok->len = 5;
            return p + 5;
        }
        break;

    case 'n':  /* null */
        if (strncmp(p, "null", 4) == 0) {
            tok->type = JSON_NULL;
            tok->start = p;
            tok->len = 4;
            return p + 4;
        }
        break;

    default:
        /* Number: [-]digits[.digits][eE[+-]digits] */
        if (*p == '-' || (*p >= '0' && *p <= '9')) {
            tok->type = JSON_NUMBER;
            tok->start = p;
            if (*p == '-') p++;
            while (*p >= '0' && *p <= '9') p++;
            if (*p == '.') {
                p++;
                while (*p >= '0' && *p <= '9') p++;
            }
            if (*p == 'e' || *p == 'E') {
                p++;
                if (*p == '+' || *p == '-') p++;
                while (*p >= '0' && *p <= '9') p++;
            }
            tok->len = (size_t)(p - tok->start);
            return p;
        }
        break;
    }

    parser->err = "unexpected character";
    parser->count--;
    return NULL;
}

/* --- Public API ---------------------------------------------------------- */

/*
 * json_parse — Parse a JSON string into tokens.
 *
 * Returns 0 on success, -1 on error (check parser->err).
 */
static inline int
json_parse(struct json_parser *parser, const char *json)
{
    memset(parser, 0, sizeof(*parser));
    if (!json || !*json) {
        parser->err = "empty input";
        return -1;
    }
    const char *end = json__parse_value(json, parser, NULL, 0);
    return end ? 0 : -1;
}

/*
 * json_get — Find a string value by key name in the top-level object.
 *
 * Copies the value into buf (null-terminated). Returns buf on success, NULL if
 * the key is not found or the value is not a string.
 */
static inline char *
json_get(const struct json_parser *parser, const char *key,
         char *buf, size_t buf_size)
{
    int i;
    size_t key_len = strlen(key);

    for (i = 0; i < parser->count; i++) {
        const struct json_tok *t = &parser->tokens[i];
        if (t->key && t->key_len == key_len &&
            memcmp(t->key, key, key_len) == 0)
        {
            if (t->type == JSON_STRING) {
                size_t copy = t->len < buf_size - 1 ? t->len : buf_size - 1;
                memcpy(buf, t->start, copy);
                buf[copy] = '\0';
                return buf;
            }
            /* For non-string types, copy raw representation */
            if (t->type == JSON_NUMBER || t->type == JSON_BOOL ||
                t->type == JSON_NULL) {
                size_t copy = t->len < buf_size - 1 ? t->len : buf_size - 1;
                memcpy(buf, t->start, copy);
                buf[copy] = '\0';
                return buf;
            }
            return NULL;
        }
    }
    return NULL;
}

/*
 * json_get_int — Get an integer value by key. Returns default_val if not found.
 */
static inline long
json_get_int(const struct json_parser *parser, const char *key, long default_val)
{
    char buf[64];
    if (json_get(parser, key, buf, sizeof(buf)))
        return strtol(buf, NULL, 10);
    return default_val;
}

/*
 * json_fmt — Format a simple JSON object into buf.
 *
 * Variadic: pairs of (key, value) strings, terminated by NULL.
 * Example: json_fmt(buf, sizeof(buf), "status", "ok", "code", "200", NULL);
 * Produces: {"status":"ok","code":"200"}
 *
 * Returns number of bytes written (excluding null terminator).
 */
static inline int
json_fmt(char *buf, size_t buf_size, ...)
{
    va_list ap;
    const char *key, *val;
    int pos = 0;
    int first = 1;

    if (buf_size < 3) return -1;

    buf[pos++] = '{';

    va_start(ap, buf_size);
    while ((key = va_arg(ap, const char *)) != NULL) {
        val = va_arg(ap, const char *);
        if (!val) break;

        int needed = snprintf(buf + pos, buf_size - (size_t)pos,
                              "%s\"%s\":\"%s\"",
                              first ? "" : ",", key, val);
        if (needed < 0 || (size_t)(pos + needed) >= buf_size - 1)
            break;
        pos += needed;
        first = 0;
    }
    va_end(ap);

    buf[pos++] = '}';
    buf[pos] = '\0';
    return pos;
}

/*
 * json_fmt_raw — Like json_fmt but values are written raw (for numbers/bools).
 *
 * val_raw: if 1, value is written without quotes; if 0, with quotes.
 * Variadic: triplets of (key, value, raw_flag_str), terminated by NULL.
 */
static inline int
json_fmt_kv(char *buf, size_t buf_size,
            const char *key, const char *val, int raw)
{
    if (raw)
        return snprintf(buf, buf_size, "{\"%s\":%s}", key, val);
    else
        return snprintf(buf, buf_size, "{\"%s\":\"%s\"}", key, val);
}

#endif /* COSMOBSD_JSON_H */
