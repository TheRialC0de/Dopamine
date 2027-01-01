#ifndef LIBJAILBREAK_DIAGLOG_H
#define LIBJAILBREAK_DIAGLOG_H

#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

// Append-only diagnostics used during bring-up on new iOS versions. Every
// message opens, writes and closes the file so logging cannot be lost when a
// process is killed during a userspace reboot. Failures are intentionally
// ignored: diagnostics must never change jailbreak behaviour.
static inline void jbdiag_vlog(const char *name, const char *fmt, va_list ap)
{
	if (!name || !fmt) return;

	char message[1792];
	int messageLen = vsnprintf(message, sizeof(message), fmt, ap);
	if (messageLen < 0) return;
	if (messageLen >= (int)sizeof(message)) messageLen = (int)sizeof(message) - 1;
	while (messageLen > 0 && (message[messageLen - 1] == '\n' || message[messageLen - 1] == '\r')) {
		message[--messageLen] = '\0';
	}

	struct timespec ts = { 0 };
	struct tm localTime = { 0 };
	char timeBuf[48] = "0000-00-00 00:00:00";
	long millis = 0;
	if (clock_gettime(CLOCK_REALTIME, &ts) == 0) {
		localtime_r(&ts.tv_sec, &localTime);
		strftime(timeBuf, sizeof(timeBuf), "%Y-%m-%d %H:%M:%S", &localTime);
		millis = ts.tv_nsec / 1000000;
	}

	char out[2304];
	int outLen = snprintf(out, sizeof(out), "[%s.%03ld] [pid=%d] %s\n", timeBuf, millis, getpid(), message);
	if (outLen <= 0) return;
	if (outLen >= (int)sizeof(out)) outLen = (int)sizeof(out) - 1;

	char path[256];
	int pathLen = snprintf(path, sizeof(path), "/var/jb/var/mobile/%s.log", name);
	if (pathLen <= 0 || pathLen >= (int)sizeof(path)) return;

	int fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
	if (fd < 0) return;

	size_t written = 0;
	while (written < (size_t)outLen) {
		ssize_t n = write(fd, out + written, (size_t)outLen - written);
		if (n <= 0) {
			if (n < 0 && errno == EINTR) continue;
			break;
		}
		written += (size_t)n;
	}
	close(fd);
}

__attribute__((format(printf, 2, 3)))
static inline void jbdiag_log(const char *name, const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	jbdiag_vlog(name, fmt, ap);
	va_end(ap);
}

#endif
