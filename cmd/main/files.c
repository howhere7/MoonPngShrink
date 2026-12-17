#ifndef _WIN32
#define _POSIX_C_SOURCE 200809L
#define _XOPEN_SOURCE 700
#endif
#include "moonbit.h"
#include <ctype.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#include <wchar.h>
#else
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#endif

static moonbit_bytes_t read_failure(int code) {
    return moonbit_make_bytes(1, code);
}

typedef struct {
    char *data;
    size_t len;
    size_t cap;
    int failed;
} str_buf;

static void buf_init(str_buf *b) {
    b->cap = 256;
    b->data = (char *)malloc(b->cap);
    b->len = 0;
    b->failed = (b->data == NULL);
}

static void buf_append(str_buf *b, const char *s, size_t n) {
    if (b->failed) return;
    if (n > INT32_MAX - b->len) {
        b->failed = 1;
        return;
    }
    if (b->len + n > b->cap) {
        size_t new_cap = b->cap * 2;
        while (new_cap < b->len + n) new_cap *= 2;
        char *next = (char *)realloc(b->data, new_cap);
        if (next == NULL) {
            b->failed = 1;
            return;
        }
        b->data = next;
        b->cap = new_cap;
    }
    memcpy(b->data + b->len, s, n);
    b->len += n;
}

static int has_png_ext_ascii(const char *name) {
    size_t n = strlen(name);
    if (n < 4) return 0;
    return name[n - 4] == '.' &&
           tolower((unsigned char)name[n - 3]) == 'p' &&
           tolower((unsigned char)name[n - 2]) == 'n' &&
           tolower((unsigned char)name[n - 1]) == 'g';
}

#ifdef _WIN32
static wchar_t *utf16_path(const char *path) {
    int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
    if (length == 0) return NULL;
    wchar_t *wide = (wchar_t *)malloc((size_t)length * sizeof(*wide));
    if (wide == NULL) return NULL;
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, wide, length)) {
        free(wide);
        return NULL;
    }
    return wide;
}

static char *utf8_from_wide(const wchar_t *wide) {
    int length = WideCharToMultiByte(CP_UTF8, 0, wide, -1, NULL, 0, NULL, NULL);
    if (length == 0) return NULL;
    char *utf8 = (char *)malloc((size_t)length);
    if (utf8 == NULL) return NULL;
    if (!WideCharToMultiByte(CP_UTF8, 0, wide, -1, utf8, length, NULL, NULL)) {
        free(utf8);
        return NULL;
    }
    return utf8;
}

static int has_png_ext_wide(const wchar_t *name) {
    size_t n = wcslen(name);
    if (n < 4) return 0;
    return name[n - 4] == L'.' &&
           towlower(name[n - 3]) == L'p' &&
           towlower(name[n - 2]) == L'n' &&
           towlower(name[n - 1]) == L'g';
}

MOONBIT_EXPORT moonbit_bytes_t shrink_read_input(moonbit_bytes_t path, int32_t limit) {
    wchar_t *wide = utf16_path((const char *)path);
    if (wide == NULL) return read_failure(1);
    HANDLE file = CreateFileW(wide, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
                              FILE_ATTRIBUTE_NORMAL, NULL);
    free(wide);
    if (file == INVALID_HANDLE_VALUE) return read_failure(1);

    LARGE_INTEGER size;
    if (GetFileType(file) != FILE_TYPE_DISK || !GetFileSizeEx(file, &size) || size.QuadPart < 0) {
        CloseHandle(file);
        return read_failure(1);
    }
    if (size.QuadPart > limit) {
        CloseHandle(file);
        return read_failure(2);
    }
    DWORD size32 = (DWORD)size.QuadPart;
    moonbit_bytes_t bytes = moonbit_make_bytes_raw((int32_t)size32 + 1);
    bytes[0] = 0;
    DWORD count = 0;
    BOOL ok = ReadFile(file, bytes + 1, size32, &count, NULL) && count == size32;
    CloseHandle(file);
    if (ok) return bytes;
    moonbit_decref(bytes);
    return read_failure(1);
}

MOONBIT_EXPORT int32_t shrink_commit_output(moonbit_bytes_t path, moonbit_bytes_t data) {
    wchar_t *dest = utf16_path((const char *)path);
    if (dest == NULL) return 1;
    size_t prefix = 0;
    for (size_t i = 0; dest[i] != 0; ++i) {
        if (dest[i] == L'\\' || dest[i] == L'/') prefix = i + 1;
    }
    if (prefix == 0 && dest[0] != 0 && dest[1] == L':') prefix = 2;
    size_t capacity = prefix + 65;
    wchar_t *temp = (wchar_t *)malloc(capacity * sizeof(*temp));
    if (temp == NULL) {
        free(dest);
        return 1;
    }
    wmemcpy(temp, dest, prefix);
    HANDLE file = INVALID_HANDLE_VALUE;
    unsigned long pid = GetCurrentProcessId();
    unsigned long long tick = GetTickCount64();
    for (unsigned i = 0; i < 32; ++i) {
        swprintf(temp + prefix, capacity - prefix, L".moonpngshrink-%lu-%llu-%u.tmp", pid, tick, i);
        file = CreateFileW(temp, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
        if (file != INVALID_HANDLE_VALUE || GetLastError() != ERROR_FILE_EXISTS) break;
    }
    int result = 1;
    if (file != INVALID_HANDLE_VALUE) {
        DWORD size = (DWORD)Moonbit_array_length(data);
        DWORD written = 0;
        BOOL ok = WriteFile(file, data, size, &written, NULL) && written == size && FlushFileBuffers(file);
        if (!CloseHandle(file)) ok = FALSE;
        if (ok && MoveFileExW(temp, dest, MOVEFILE_WRITE_THROUGH)) {
            result = 0;
        } else {
            if (ok) {
                DWORD error = GetLastError();
                if (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS ||
                    GetFileAttributesW(dest) != INVALID_FILE_ATTRIBUTES) result = 2;
            }
            DeleteFileW(temp);
        }
    }
    free(temp);
    free(dest);
    return result;
}

static void walk_dir_win(const wchar_t *base, const wchar_t *rel, str_buf *out) {
    if (out->failed) return;
    size_t base_len = wcslen(base);
    size_t rel_len = wcslen(rel);
    size_t pat_cap = base_len + rel_len + 6;
    wchar_t *pattern = (wchar_t *)malloc(pat_cap * sizeof(wchar_t));
    if (pattern == NULL) {
        out->failed = 1;
        return;
    }
    if (rel_len == 0) {
        swprintf(pattern, pat_cap, L"%ls\\*", base);
    } else {
        swprintf(pattern, pat_cap, L"%ls\\%ls\\*", base, rel);
    }
    WIN32_FIND_DATAW ffd;
    HANDLE hFind = FindFirstFileW(pattern, &ffd);
    free(pattern);
    if (hFind == INVALID_HANDLE_VALUE) {
        if (GetLastError() != ERROR_FILE_NOT_FOUND) out->failed = 1;
        return;
    }
    do {
        if (wcscmp(ffd.cFileName, L".") == 0 || wcscmp(ffd.cFileName, L"..") == 0) continue;
        // Skip reparse points (symlinks/junctions) to avoid cycles.
        if (ffd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) continue;
        size_t name_len = wcslen(ffd.cFileName);
        size_t child_cap = rel_len + name_len + 3;
        wchar_t *child_rel = (wchar_t *)malloc(child_cap * sizeof(wchar_t));
        if (child_rel == NULL) {
            out->failed = 1;
            break;
        }
        if (rel_len == 0) {
            wcscpy(child_rel, ffd.cFileName);
        } else {
            swprintf(child_rel, child_cap, L"%ls/%ls", rel, ffd.cFileName);
        }
        if (ffd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
            walk_dir_win(base, child_rel, out);
        } else if (has_png_ext_wide(ffd.cFileName)) {
            char *utf8 = utf8_from_wide(child_rel);
            if (utf8 == NULL) {
                out->failed = 1;
            } else {
                buf_append(out, utf8, strlen(utf8) + 1);
                free(utf8);
            }
        }
        free(child_rel);
    } while (!out->failed && FindNextFileW(hFind, &ffd));
    if (!out->failed && GetLastError() != ERROR_NO_MORE_FILES) out->failed = 1;
    FindClose(hFind);
}

MOONBIT_EXPORT moonbit_bytes_t shrink_list_pngs(moonbit_bytes_t path) {
    wchar_t *wide = utf16_path((const char *)path);
    if (wide == NULL) return read_failure(1);
    DWORD attr = GetFileAttributesW(wide);
    if (attr == INVALID_FILE_ATTRIBUTES || !(attr & FILE_ATTRIBUTE_DIRECTORY)) {
        free(wide);
        return read_failure(1);
    }
    str_buf buf;
    buf_init(&buf);
    buf_append(&buf, "\0", 1);
    walk_dir_win(wide, L"", &buf);
    free(wide);
    if (buf.failed) {
        free(buf.data);
        return read_failure(1);
    }
    moonbit_bytes_t res = moonbit_make_bytes_raw((int32_t)buf.len);
    memcpy(res, buf.data, buf.len);
    free(buf.data);
    return res;
}

MOONBIT_EXPORT int32_t shrink_path_exists(moonbit_bytes_t path) {
    wchar_t *wide = utf16_path((const char *)path);
    if (!wide) return 1;
    int result = GetFileAttributesW(wide) != INVALID_FILE_ATTRIBUTES;
    free(wide);
    return result;
}

static int ensure_component(wchar_t *dir) {
    DWORD a = GetFileAttributesW(dir);
    if (a == INVALID_FILE_ATTRIBUTES) {
        if (!CreateDirectoryW(dir, NULL) && GetLastError() != ERROR_ALREADY_EXISTS) return 1;
        a = GetFileAttributesW(dir);
    }
    return a == INVALID_FILE_ATTRIBUTES || !(a & FILE_ATTRIBUTE_DIRECTORY) ||
           (a & FILE_ATTRIBUTE_REPARSE_POINT);
}

static int ensure_dir_wide(wchar_t *dir) {
    size_t len = wcslen(dir);
    if (len == 0) return 0;
    for (size_t i = 0; i < len; ++i) {
        if (dir[i] == L'/') dir[i] = L'\\';
    }
    while (len > 1 && dir[len - 1] == L'\\' && !(len == 3 && dir[1] == L':')) {
        dir[--len] = 0;
    }
    size_t start = 0;
    if (len > 2 && dir[0] == L'\\' && dir[1] == L'\\') {
        wchar_t *share = wcschr(dir + 2, L'\\');
        if (!share) return 1;
        start = (size_t)(share - dir) + 1;
    }
    for (size_t i = start; i < len; ++i) {
        if (dir[i] == L'\\') {
            if (i == 0 || (i == 2 && dir[1] == L':')) continue;
            dir[i] = 0;
            int failed = ensure_component(dir);
            dir[i] = L'\\';
            if (failed) return 1;
        }
    }
    return ensure_component(dir);
}

MOONBIT_EXPORT int32_t shrink_ensure_dir(moonbit_bytes_t path) {
    wchar_t *wide = utf16_path((const char *)path);
    if (wide == NULL) return 1;
    int res = ensure_dir_wide(wide);
    free(wide);
    return res;
}

static wchar_t *normalize_win_path(const char *path) {
    wchar_t *wide = utf16_path(path);
    if (wide == NULL) return NULL;
    DWORD needed = GetFullPathNameW(wide, 0, NULL, NULL);
    if (needed == 0) {
        free(wide);
        return NULL;
    }
    wchar_t *full = (wchar_t *)malloc((size_t)(needed + 1) * sizeof(wchar_t));
    if (full == NULL) {
        free(wide);
        return NULL;
    }
    DWORD got = GetFullPathNameW(wide, needed + 1, full, NULL);
    free(wide);
    if (got == 0) {
        free(full);
        return NULL;
    }
    size_t len = wcslen(full);
    for (size_t i = 0; i < len; ++i) {
        if (full[i] == L'/') full[i] = L'\\';
        full[i] = towlower(full[i]);
    }
    while (len > 1 && full[len - 1] == L'\\' && !(len == 3 && full[1] == L':')) {
        full[--len] = 0;
    }
    return full;
}

static int is_prefix_win(const wchar_t *a, const wchar_t *b) {
    size_t la = wcslen(a);
    size_t lb = wcslen(b);
    if (la > lb) return 0;
    if (wcsncmp(a, b, la) != 0) return 0;
    return lb == la || b[la] == L'\\' || (la > 0 && a[la - 1] == L'\\');
}

MOONBIT_EXPORT int32_t shrink_is_same_or_nested(moonbit_bytes_t a, moonbit_bytes_t b) {
    wchar_t *pa = normalize_win_path((const char *)a);
    wchar_t *pb = normalize_win_path((const char *)b);
    if (pa == NULL || pb == NULL) {
        free(pa);
        free(pb);
        return 1;
    }
    int overlap = is_prefix_win(pa, pb) || is_prefix_win(pb, pa);
    free(pa);
    free(pb);
    return overlap ? 1 : 0;
}

MOONBIT_EXPORT uint64_t shrink_monotonic_ms(void) {
    return GetTickCount64();
}
#else
MOONBIT_EXPORT moonbit_bytes_t shrink_read_input(moonbit_bytes_t path, int32_t limit) {
    int fd = open((const char *)path, O_RDONLY | O_NONBLOCK);
    if (fd < 0) return read_failure(1);
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size < 0) {
        close(fd);
        return read_failure(1);
    }
    if (info.st_size > limit) {
        close(fd);
        return read_failure(2);
    }
    FILE *file = fdopen(fd, "rb");
    if (file == NULL) {
        close(fd);
        return read_failure(1);
    }
    size_t size = (size_t)info.st_size;
    moonbit_bytes_t bytes = moonbit_make_bytes_raw((int32_t)size + 1);
    bytes[0] = 0;
    int full = fread(bytes + 1, 1, size, file) == size;
    int extra = full && fgetc(file) != EOF;
    int ok = full && !extra && !ferror(file);
    if (fclose(file) != 0) ok = 0;
    if (ok) return bytes;
    moonbit_decref(bytes);
    return read_failure(extra && size == (size_t)limit ? 2 : 1);
}

MOONBIT_EXPORT int32_t shrink_commit_output(moonbit_bytes_t path, moonbit_bytes_t data) {
    const char *dest = (const char *)path;
    const char *slash = strrchr(dest, '/');
    size_t prefix = slash == NULL ? 0 : (size_t)(slash - dest) + 1;
    const char suffix[] = ".moonpngshrink-XXXXXX";
    char *temp = (char *)malloc(prefix + sizeof(suffix));
    if (temp == NULL) return 1;
    memcpy(temp, dest, prefix);
    memcpy(temp + prefix, suffix, sizeof(suffix));
    int fd = mkstemp(temp);
    int result = 1;
    if (fd >= 0) {
        size_t size = (size_t)Moonbit_array_length(data);
        size_t done = 0;
        while (done < size) {
            ssize_t written = write(fd, data + done, size - done);
            if (written < 0 && errno == EINTR) continue;
            if (written <= 0) break;
            done += (size_t)written;
        }
        int ok = done == size && fsync(fd) == 0;
        if (close(fd) != 0) ok = 0;
        if (ok) {
            if (link(temp, dest) == 0) result = 0;
            else if (errno == EEXIST) result = 2;
        }
        unlink(temp);
    }
    free(temp);
    return result;
}

static void walk_dir_posix(const char *base, const char *rel, str_buf *out) {
    if (out->failed) return;
    size_t base_len = strlen(base);
    size_t rel_len = strlen(rel);
    size_t dir_cap = base_len + rel_len + 3;
    char *dir_path = (char *)malloc(dir_cap);
    if (dir_path == NULL) {
        out->failed = 1;
        return;
    }
    if (rel_len == 0) {
        strcpy(dir_path, base);
    } else {
        snprintf(dir_path, dir_cap, "%s/%s", base, rel);
    }
    DIR *dir = opendir(dir_path);
    if (dir == NULL) {
        out->failed = 1;
        free(dir_path);
        return;
    }
    while (!out->failed) {
        errno = 0;
        struct dirent *entry = readdir(dir);
        if (!entry) {
            if (errno) out->failed = 1;
            break;
        }
        if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) continue;
        size_t name_len = strlen(entry->d_name);
        size_t full_cap = strlen(dir_path) + name_len + 2;
        char *full_path = (char *)malloc(full_cap);
        size_t child_cap = rel_len + name_len + 2;
        char *child_rel = (char *)malloc(child_cap);
        if (full_path == NULL || child_rel == NULL) {
            free(full_path);
            free(child_rel);
            out->failed = 1;
            break;
        }
        snprintf(full_path, full_cap, "%s/%s", dir_path, entry->d_name);
        if (rel_len == 0) {
            strcpy(child_rel, entry->d_name);
        } else {
            snprintf(child_rel, child_cap, "%s/%s", rel, entry->d_name);
        }
        struct stat st;
        if (lstat(full_path, &st) == 0) {
            if (S_ISDIR(st.st_mode)) {
                walk_dir_posix(base, child_rel, out);
            } else if (S_ISREG(st.st_mode) && has_png_ext_ascii(entry->d_name)) {
                buf_append(out, child_rel, strlen(child_rel) + 1);
            }
        } else {
            out->failed = 1;
        }
        free(full_path);
        free(child_rel);
    }
    closedir(dir);
    free(dir_path);
}

MOONBIT_EXPORT moonbit_bytes_t shrink_list_pngs(moonbit_bytes_t path) {
    struct stat st;
    if (stat((const char *)path, &st) != 0 || !S_ISDIR(st.st_mode)) {
        return read_failure(1);
    }
    str_buf buf;
    buf_init(&buf);
    buf_append(&buf, "\0", 1);
    walk_dir_posix((const char *)path, "", &buf);
    if (buf.failed) {
        free(buf.data);
        return read_failure(1);
    }
    moonbit_bytes_t res = moonbit_make_bytes_raw((int32_t)buf.len);
    memcpy(res, buf.data, buf.len);
    free(buf.data);
    return res;
}

MOONBIT_EXPORT int32_t shrink_path_exists(moonbit_bytes_t path) {
    struct stat st;
    return lstat((const char *)path, &st) == 0;
}

static int ensure_component(const char *dir) {
    struct stat st;
    if (lstat(dir, &st) != 0) {
        if (errno != ENOENT || (mkdir(dir, 0755) != 0 && errno != EEXIST)) return 1;
        if (lstat(dir, &st) != 0) return 1;
    }
    return !S_ISDIR(st.st_mode);
}

MOONBIT_EXPORT int32_t shrink_ensure_dir(moonbit_bytes_t path) {
    const char *src = (const char *)path;
    size_t len = strlen(src);
    if (len == 0) return 0;
    char *copy = (char *)malloc(len + 1);
    if (copy == NULL) return 1;
    memcpy(copy, src, len + 1);
    while (len > 1 && copy[len - 1] == '/') copy[--len] = 0;
    for (size_t i = 1; i < len; ++i) {
        if (copy[i] == '/') {
            copy[i] = 0;
            if (ensure_component(copy)) {
                free(copy);
                return 1;
            }
            copy[i] = '/';
        }
    }
    int res = ensure_component(copy);
    free(copy);
    return res;
}

static char *normalize_posix_path(const char *path) {
    char *resolved = realpath(path, NULL);
    if (resolved != NULL) return resolved;
    // Never append unresolved ".." components to a trusted prefix.
    if (!*path || errno != ENOENT) return NULL;
    // Resolve nearest existing parent and append the remaining suffix.
    size_t len = strlen(path);
    char *copy = (char *)malloc(len + 1);
    if (copy == NULL) return NULL;
    memcpy(copy, path, len + 1);
    char *cut = copy + len;
    while (cut > copy) {
        while (cut > copy && *cut != '/') --cut;
        if (cut == copy) break;
        if (cut[1] == '.' && cut[2] == '.' && (!cut[3] || cut[3] == '/')) {
            free(copy);
            return NULL;
        }
        *cut = 0;
        char *parent = realpath(copy, NULL);
        *cut = '/';
        if (parent != NULL) {
            size_t plen = strlen(parent);
            size_t slen = strlen(cut);
            char *out = (char *)malloc(plen + slen + 1);
            if (out != NULL) {
                memcpy(out, parent, plen);
                memcpy(out + plen, cut, slen + 1);
            }
            free(parent);
            free(copy);
            return out;
        }
        --cut;
    }
    if (*copy == '/') return copy;
    char cwd[PATH_MAX];
    if (getcwd(cwd, sizeof(cwd)) == NULL) {
        free(copy);
        return NULL;
    }
    size_t clen = strlen(cwd);
    char *out = (char *)malloc(clen + len + 2);
    if (out != NULL) {
        snprintf(out, clen + len + 2, "%s/%s", cwd, copy);
    }
    free(copy);
    return out;
}

static int is_prefix_posix(const char *a, const char *b) {
    size_t la = strlen(a);
    size_t lb = strlen(b);
    if (la > lb) return 0;
    if (strncmp(a, b, la) != 0) return 0;
    return lb == la || b[la] == '/' || (la > 0 && a[la - 1] == '/');
}

MOONBIT_EXPORT int32_t shrink_is_same_or_nested(moonbit_bytes_t a, moonbit_bytes_t b) {
    char *pa = normalize_posix_path((const char *)a);
    char *pb = normalize_posix_path((const char *)b);
    if (pa == NULL || pb == NULL) {
        free(pa);
        free(pb);
        return 1;
    }
    int overlap = is_prefix_posix(pa, pb) || is_prefix_posix(pb, pa);
    free(pa);
    free(pb);
    return overlap ? 1 : 0;
}

MOONBIT_EXPORT uint64_t shrink_monotonic_ms(void) {
    struct timespec time;
    if (clock_gettime(CLOCK_MONOTONIC, &time) != 0) return 0;
    return (uint64_t)time.tv_sec * 1000 + (uint64_t)time.tv_nsec / 1000000;
}
#endif
