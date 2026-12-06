#ifndef _WIN32
#define _POSIX_C_SOURCE 200809L
#endif
#include "moonbit.h"
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#include <wchar.h>
#else
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#endif

static moonbit_bytes_t read_failure(int code) {
    return moonbit_make_bytes(1, code);
}

#ifdef _WIN32
static wchar_t *utf16_path(const char *path) {
    int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
    if (length == 0) return NULL;
    wchar_t *wide = malloc((size_t)length * sizeof(*wide));
    if (wide == NULL) return NULL;
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, wide, length)) {
        free(wide);
        return NULL;
    }
    return wide;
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
    wchar_t *temp = malloc(capacity * sizeof(*temp));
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
    char *temp = malloc(prefix + sizeof(suffix));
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

MOONBIT_EXPORT uint64_t shrink_monotonic_ms(void) {
    struct timespec time;
    if (clock_gettime(CLOCK_MONOTONIC, &time) != 0) return 0;
    return (uint64_t)time.tv_sec * 1000 + (uint64_t)time.tv_nsec / 1000000;
}
#endif
