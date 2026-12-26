/*
 * wxd - wait for the phone-fed weather file to change, then run wxswap.sh.
 *
 * The phone already pushes weather to the watch through Samsung's weather sync,
 * which writes the shared weather database file over Bluetooth. The old loop
 * woke the CPU every 60 s to stat that file. This daemon instead blocks in the
 * kernel on an inotify watch of the file's directory and wakes only when the
 * phone writes the file. No periodic wakeups. One slow safety pass (default
 * every hour, SAFETY=3600) still runs, for staleness and the fallback cache.
 *
 *   wxd [DBFILE]
 *
 * Environment:
 *   ART      watch work dir, default /opt/usr/media/wc
 *   SAFETY   seconds between safety passes, default 3600; 0 = no safety pass
 *   WX_CMD   command to run instead of "sh $ART/wxswap.sh" (tests)
 *
 * Build: tools/wxd-build.sh   (watch binary -> tools/bin/wxd, PC -> tmp/wxd-pc)
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define DB_DEFAULT "/opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt"
#define LOG_MAX 65536

static volatile sig_atomic_t g_stop = 0;
static const char *g_art;
static char g_pid[600], g_log[600];

static void on_sig(int s) { (void)s; g_stop = 1; }

static void logline(const char *msg) {
  struct stat st;
  if (stat(g_log, &st) == 0 && st.st_size > LOG_MAX) {
    char old[620];
    snprintf(old, sizeof old, "%s.old", g_log);
    rename(g_log, old);
  }
  FILE *f = fopen(g_log, "a");
  if (!f) return;
  time_t now = time(NULL);
  struct tm tm;
  localtime_r(&now, &tm);
  char ts[32];
  strftime(ts, sizeof ts, "%Y-%m-%d %H:%M:%S", &tm);
  fprintf(f, "%s %s\n", ts, msg);
  fclose(f);
}

/* Another wxd alive? Check the PID file and that /proc/<pid>/cmdline is wxd. */
static int other_running(void) {
  FILE *f = fopen(g_pid, "r");
  if (!f) return 0;
  long p = 0;
  if (fscanf(f, "%ld", &p) != 1) { fclose(f); return 0; }
  fclose(f);
  if (p <= 1 || p == (long)getpid()) return 0;
  char path[64], buf[256];
  snprintf(path, sizeof path, "/proc/%ld/cmdline", p);
  f = fopen(path, "r");
  if (!f) return 0;
  size_t n = fread(buf, 1, sizeof buf - 1, f);
  fclose(f);
  buf[n] = 0;
  for (size_t i = 0; i < n; i++)
    if (buf[i] == 0) buf[i] = ' ';
  return strstr(buf, "wxd") != NULL;
}

static void write_pid(void) {
  FILE *f = fopen(g_pid, "w");
  if (f) { fprintf(f, "%ld\n", (long)getpid()); fclose(f); }
}

/* Run the update command and wait for it to finish. */
static void run_update(const char *why) {
  char cmd[1024];
  const char *env = getenv("WX_CMD");
  if (env && *env)
    snprintf(cmd, sizeof cmd, "%s", env);
  else
    snprintf(cmd, sizeof cmd, "sh '%s/wxswap.sh' >/dev/null 2>&1", g_art);
  char line[1100];
  snprintf(line, sizeof line, "%s: wxswap", why);
  logline(line);
  pid_t pid = fork();
  if (pid == 0) {
    execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
    _exit(127);
  }
  if (pid > 0) {
    int st;
    while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
  }
}

/* Read pending inotify events; return 1 if our DB file was touched. */
static int drain_events(int fd, const char *base) {
  int hit = 0;
  char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
  for (;;) {
    ssize_t n = read(fd, buf, sizeof buf);
    if (n <= 0) break;
    for (char *p = buf; p < buf + n;) {
      struct inotify_event *ev = (struct inotify_event *)p;
      if (ev->mask & IN_Q_OVERFLOW) hit = 1;
      if (ev->len > 0 && strcmp(ev->name, base) == 0) hit = 1;
      p += sizeof(struct inotify_event) + ev->len;
    }
  }
  return hit;
}

int main(int argc, char **argv) {
  const char *db = NULL;
  for (int i = 1; i < argc; i++) {
    if (argv[i][0] != '-') { db = argv[i]; break; }
  }
  if (!db) db = DB_DEFAULT;
  g_art = getenv("ART");
  if (!g_art || !*g_art) g_art = "/opt/usr/media/wc";
  long safety = 3600;
  const char *s = getenv("SAFETY");
  if (s && *s) safety = strtol(s, NULL, 10);
  if (safety < 0) safety = 0;

  snprintf(g_pid, sizeof g_pid, "%s/.wxswapd.pid", g_art);
  snprintf(g_log, sizeof g_log, "%s/.wxswapd.log", g_art);

  if (other_running()) {
    char line[700];
    snprintf(line, sizeof line, "another wxd (%s) is running; waiting", g_pid);
    logline(line);
    return 0;
  }

  /* Watch the directory, not the file: Samsung replaces the file by rename, so
   * a watch on the old inode would go silent after the first update. */
  char dir[600];
  const char *slash = strrchr(db, '/');
  const char *base;
  if (slash) {
    size_t len = (size_t)(slash - db);
    if (len >= sizeof dir) len = sizeof dir - 1;
    memcpy(dir, db, len);
    dir[len] = 0;
    base = slash + 1;
  } else {
    snprintf(dir, sizeof dir, ".");
    base = db;
  }

  /* NONBLOCK: drain_events must never block on a second read after poll. */
  int fd = inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
  if (fd < 0) {
    logline("inotify_init failed");
    return 1;
  }
  int wd = inotify_add_watch(fd, dir,
                             IN_CLOSE_WRITE | IN_MOVED_TO | IN_CREATE | IN_MODIFY);
  if (wd < 0) {
    char line[700];
    snprintf(line, sizeof line, "cannot watch %s: %s", dir, strerror(errno));
    logline(line);
    close(fd);
    return 1;
  }

  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = on_sig;
  sigaction(SIGTERM, &sa, NULL);
  sigaction(SIGINT, &sa, NULL);
  signal(SIGPIPE, SIG_IGN);

  write_pid();
  char line[700];
  if (safety > 0)
    snprintf(line, sizeof line, "started, file wait on %s, safety %lds", base, safety);
  else
    snprintf(line, sizeof line, "started, file wait on %s, no safety pass", base);
  logline(line);

  /* One pass immediately: after a start the dial may be behind. */
  run_update("start");
  time_t next_safety = time(NULL) + safety;

  while (!g_stop) {
    int timeout = -1;
    if (safety > 0) {
      time_t now = time(NULL);
      long left = (long)(next_safety - now);
      if (left < 0) left = 0;
      timeout = (int)(left > 3600 ? 3600000 : left * 1000);
    }
    struct pollfd pfd;
    pfd.fd = fd;
    pfd.events = POLLIN;
    int r = poll(&pfd, 1, timeout);
    if (r < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (r > 0) {
      int hit = drain_events(fd, base);
      if (!hit) continue;
      /* Let a burst of writes settle, then drop what arrived meanwhile. */
      struct timespec ts = {0, 300 * 1000 * 1000};
      nanosleep(&ts, NULL);
      drain_events(fd, base);
      run_update("change");
      next_safety = time(NULL) + safety;
    } else if (safety > 0 && time(NULL) >= next_safety) {
      run_update("safety");
      next_safety = time(NULL) + safety;
    }
  }

  char pidbuf[32];
  snprintf(pidbuf, sizeof pidbuf, "%ld", (long)getpid());
  FILE *pf = fopen(g_pid, "r");
  if (pf) {
    long old = 0;
    if (fscanf(pf, "%ld", &old) == 1 && old == (long)getpid()) unlink(g_pid);
    fclose(pf);
  }
  logline("stopped");
  close(fd);
  return 0;
}
