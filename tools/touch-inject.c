/*
 * touch-inject - tap the watch's screen from the outside.
 *
 *   touch-inject X Y [MS] [mt|single]
 *                             one tap, held for MS ms (default 60). "single"
 *                             speaks the old ABS_X/ABS_Y protocol with no MT
 *                             slots, for stacks that never learned MT-B.
 *
 * Why this exists: the watch is only reachable over sdb, and sdb cannot inject
 * touch. Without it, an app's touch handling can only be "seen" by a finger on
 * the panel, which makes a layout change impossible to check. This creates a
 * virtual multitouch digitizer through /dev/uinput; libinput (and therefore
 * enlightenment, and therefore the app window) treats it exactly like the real
 * sec_touchscreen, so a tap here proves the app's own hit-testing, not just a
 * function call inside the app.
 *
 * Built statically for the watch by tools/touch-tap.sh.
 */
#include <fcntl.h>
#include <linux/uinput.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define SCREEN 360

static int fd = -1;

static void emit(int type, int code, int val)
{
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.code = code;
    ev.value = val;
    if (write(fd, &ev, sizeof(ev)) != (ssize_t)sizeof(ev))
        fprintf(stderr, "write failed\n");
}

static void sync_report(void)
{
    emit(EV_SYN, SYN_REPORT, 0);
}

int main(int argc, char **argv)
{
    if (argc < 3) {
        fprintf(stderr, "usage: %s X Y [MS]\n", argv[0]);
        return 2;
    }
    int x = atoi(argv[1]);
    int y = atoi(argv[2]);
    int ms = argc > 3 ? atoi(argv[3]) : 60;
    int single = argc > 4 && !strcmp(argv[4], "single");
    if (x < 0 || x >= SCREEN || y < 0 || y >= SCREEN) {
        fprintf(stderr, "%d,%d is off the 360x360 panel\n", x, y);
        return 2;
    }

    fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
    if (fd < 0) {
        perror("open /dev/uinput");
        return 1;
    }

    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_KEYBIT, BTN_TOUCH);
    ioctl(fd, UI_SET_EVBIT, EV_ABS);
    ioctl(fd, UI_SET_ABSBIT, ABS_X);
    ioctl(fd, UI_SET_ABSBIT, ABS_Y);
    if (!single) {
        ioctl(fd, UI_SET_ABSBIT, ABS_MT_SLOT);
        ioctl(fd, UI_SET_ABSBIT, ABS_MT_TRACKING_ID);
        ioctl(fd, UI_SET_ABSBIT, ABS_MT_POSITION_X);
        ioctl(fd, UI_SET_ABSBIT, ABS_MT_POSITION_Y);
        ioctl(fd, UI_SET_KEYBIT, BTN_TOOL_FINGER);
    }
    ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_DIRECT);

    struct uinput_user_dev dev;
    memset(&dev, 0, sizeof(dev));
    snprintf(dev.name, UINPUT_MAX_NAME_SIZE, "sdb-touch-inject");
    dev.id.bustype = BUS_VIRTUAL;
    dev.id.vendor = 0x0001;
    dev.id.product = 0x0001;
    dev.id.version = 1;
    dev.absmin[ABS_X] = 0;
    dev.absmax[ABS_X] = SCREEN - 1;
    dev.absmin[ABS_Y] = 0;
    dev.absmax[ABS_Y] = SCREEN - 1;
    dev.absmin[ABS_MT_POSITION_X] = 0;
    dev.absmax[ABS_MT_POSITION_X] = SCREEN - 1;
    dev.absmin[ABS_MT_POSITION_Y] = 0;
    dev.absmax[ABS_MT_POSITION_Y] = SCREEN - 1;
    dev.absmin[ABS_MT_SLOT] = 0;
    dev.absmax[ABS_MT_SLOT] = 9;
    dev.absmin[ABS_MT_TRACKING_ID] = 0;
    dev.absmax[ABS_MT_TRACKING_ID] = 65535;
    if (write(fd, &dev, sizeof(dev)) != (ssize_t)sizeof(dev)) {
        perror("write device description");
        return 1;
    }
    if (ioctl(fd, UI_DEV_CREATE) < 0) {
        perror("UI_DEV_CREATE");
        return 1;
    }

    /* enlightenment's input backend finds devices through udev, not by hotplug
     * notification alone: right after UI_DEV_CREATE it logs "device /sys/...
     * does not exist" and the tap goes nowhere. Four seconds is what it takes
     * on this watch for udev to settle the entry and E to enrol the device. */
    usleep(4000000);

    if (!single) {
        emit(EV_ABS, ABS_MT_SLOT, 0);
        emit(EV_ABS, ABS_MT_TRACKING_ID, 4242);
        emit(EV_ABS, ABS_MT_POSITION_X, x);
        emit(EV_ABS, ABS_MT_POSITION_Y, y);
    }
    emit(EV_ABS, ABS_X, x);
    emit(EV_ABS, ABS_Y, y);
    if (!single) emit(EV_KEY, BTN_TOOL_FINGER, 1);
    emit(EV_KEY, BTN_TOUCH, 1);
    sync_report();
    usleep(ms * 1000);
    if (!single) {
        emit(EV_ABS, ABS_MT_SLOT, 0);
        emit(EV_ABS, ABS_MT_TRACKING_ID, -1);
        emit(EV_KEY, BTN_TOOL_FINGER, 0);
    }
    emit(EV_KEY, BTN_TOUCH, 0);
    sync_report();

    usleep(800000);
    ioctl(fd, UI_DEV_DESTROY);
    close(fd);
    printf("tapped %d,%d for %d ms\n", x, y, ms);
    return 0;
}
