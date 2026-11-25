/*
 * wake-watch - turn the watch's screen on from sdb.
 *
 *   wake-watch [SECONDS]     default 5
 *
 * A suspended app (which is what the watch does to whatever is in the
 * foreground once the panel goes dark) cannot answer touches or read its own
 * queue file, so anything that needs the UI awake first has to wake the device.
 * There is no "screen on" command on this firmware; the one wake source that is
 * reachable from here is the system alarm server, and an alarm wakes the panel
 * and brings its consumer to the front. The alarm is a one-shot in the server,
 * so this leaves nothing behind.
 *
 * Built by tools/wake-watch.sh.
 */
#include <app_alarm.h>
#include <app_control.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv)
{
    int secs = argc > 1 ? atoi(argv[1]) : 5;
    if (secs < 1 || secs > 300) secs = 5;

    int id = 0;
    /* A NULL app control is refused with EINVAL, so the alarm carries a launch
     * of the Clock app: waking the panel and putting it in front is the point. */
    app_control_h ctl = NULL;
    if (app_control_create(&ctl) != APP_CONTROL_ERROR_NONE) return 1;
    app_control_set_app_id(ctl, "org.matrix.clock");

    /* Tizen 4.0 signature: (app_control, delay, period, alarm_id) */
    int rc = alarm_schedule_after_delay(ctl, secs, 0, &id);
    app_control_destroy(ctl);
    printf("wake alarm in %ds rc=%d id=%d\n", secs, rc, id);
    return rc == ALARM_ERROR_NONE ? 0 : 1;
}
