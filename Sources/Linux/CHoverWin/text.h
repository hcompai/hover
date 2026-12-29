// Conversions between the encodings the headers use: UTF-8, UTF-16 (uint16_t) and UTF-32 (wchar_t on Linux). Internal to CHoverWin.
#pragma once
#include <stddef.h>
#include <stdint.h>

/// UTF-8 to a zero-ended wchar_t string; a byte that is not UTF-8 is taken as Latin-1. Freed with free().
wchar_t *hvx_wide_from_utf8(const char *text, size_t length);
/// A zero-ended wchar_t string to UTF-8. Freed with free().
char *hvx_utf8_from_wide(const wchar_t *text);
/// A zero-ended UTF-16 string, or `count` units of one (-1: up to its zero), to UTF-8; `length` gets its length. Freed with free().
char *hvx_utf8_from_utf16(const uint16_t *text, ptrdiff_t count, size_t *length);
/// UTF-8 to a zero-ended UTF-16 string; `units` gets its length without the zero. Freed with free().
uint16_t *hvx_utf16_from_utf8(const char *text, size_t length, size_t *units);
