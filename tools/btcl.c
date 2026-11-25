/*
 * btcl - Bluetooth from the command line, on the watch, as root over sdb.
 *
 *   btcl status               adapter state, name, address, visibility, bonds
 *   btcl scan [seconds]       classic inquiry, one line per device found
 *   btcl bond   <address>     create a bond and wait for it to land
 *   btcl unbond <address>     destroy a bond
 *
 * Why this exists: the Settings -> Bluetooth app cannot be driven blind (this
 * firmware has no readable framebuffer), so the pairing mechanics are proved
 * through the same CAPI calls the app makes, with text for output. It is also
 * what tools/bt-cli.sh uses to check the adapter without rebuilding the app.
 *
 * The one thing it cannot do is make the *local* adapter discoverable: the 4.0
 * wearable CAPI has bt_adapter_get_visibility() and no setter, so that is still
 * `hciconfig hci0 piscan` (tools/bt-discoverable.sh), which bluez persists into
 * /var/lib/bluetooth/<adapter>/settings.
 */
#include <bluetooth.h>
#include <glib.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int n_found;
static volatile int finished;
static GMainLoop *loop;

/* The CAPI delivers discovery through the default GLib context, so a plain
 * CLI that only calls the setter never sees a device: the events sit in a queue
 * nobody runs. Every wait below is a main loop, not a sleep. */
static gboolean on_scan_timeout(gpointer data)
{
    (void)data;
    int rc = bt_adapter_stop_device_discovery();
    printf("scan window closed (stop rc=%d)\n", rc);
    fflush(stdout);
    if (loop) g_main_loop_quit(loop);
    return G_SOURCE_REMOVE;
}

static void on_discovery(int result, bt_adapter_device_discovery_state_e state,
                         bt_adapter_device_discovery_info_s *info, void *user_data)
{
    (void)user_data;
    switch (state) {
    case BT_ADAPTER_DEVICE_DISCOVERY_STARTED:
        printf("discovery started (result=%d)\n", result);
        break;
    case BT_ADAPTER_DEVICE_DISCOVERY_FOUND:
        if (!info) break;
        n_found++;
        printf("found %-17s | %-26s | major=%d minor=%d rssi=%d bonded=%d\n",
               info->remote_address ? info->remote_address : "?",
               (info->remote_name && info->remote_name[0]) ? info->remote_name : "(no name)",
               (int)info->bt_class.major_device_class,
               (int)info->bt_class.minor_device_class,
               info->rssi, info->is_bonded ? 1 : 0);
        break;
    case BT_ADAPTER_DEVICE_DISCOVERY_FINISHED:
        printf("discovery finished (result=%d), %d device(s)\n", result, n_found);
        finished = 1;
        if (loop) g_main_loop_quit(loop);
        break;
    }
    fflush(stdout);
}

static bool on_bonded(bt_device_info_s *d, void *user_data)
{
    (void)user_data;
    if (!d) return false;
    printf("bonded %-17s | %-26s | connected=%d\n",
           d->remote_address ? d->remote_address : "?",
           (d->remote_name && d->remote_name[0]) ? d->remote_name : "(no name)",
           d->is_connected ? 1 : 0);
    fflush(stdout);
    return true;
}

static int show_bonded(void)
{
    printf("bonds:\n");
    fflush(stdout);
    int rc = bt_adapter_foreach_bonded_device(on_bonded, NULL);
    if (rc != BT_ERROR_NONE) printf("  (foreach bonded failed rc=%d)\n", rc);
    return rc;
}

static int cmd_status(void)
{
    bt_adapter_state_e st = BT_ADAPTER_DISABLED;
    int rc = bt_adapter_get_state(&st);
    printf("adapter state rc=%d state=%d (%s)\n", rc, (int)st,
           st == BT_ADAPTER_ENABLED ? "ON" : st == BT_ADAPTER_DISABLED ? "OFF" : "other/unknown");

    char *name = NULL, *addr = NULL;
    if (bt_adapter_get_name(&name) == BT_ERROR_NONE) {
        printf("name    %s\n", name ? name : "?");
        free(name);
    }
    if (bt_adapter_get_address(&addr) == BT_ERROR_NONE) {
        printf("address %s\n", addr ? addr : "?");
        free(addr);
    }

    bt_adapter_visibility_mode_e vis = BT_ADAPTER_VISIBILITY_MODE_NON_DISCOVERABLE;
    int dur = 0;
    if (bt_adapter_get_visibility(&vis, &dur) == BT_ERROR_NONE) {
        /* 0 = non-discoverable, 1 = discoverable, 2 = limited discoverable */
        printf("visible %d (%s) duration=%d\n", (int)vis,
               vis == BT_ADAPTER_VISIBILITY_MODE_NON_DISCOVERABLE ? "NOT discoverable"
               : vis == BT_ADAPTER_VISIBILITY_MODE_GENERAL_DISCOVERABLE ? "discoverable"
               : "limited discoverable",
               dur);
    }

    bool disc = false;
    if (bt_adapter_is_discovering(&disc) == BT_ERROR_NONE)
        printf("scanning %d\n", disc ? 1 : 0);

    show_bonded();
    return 0;
}

static int cmd_scan(int seconds)
{
    int rc = bt_adapter_set_device_discovery_state_changed_cb(on_discovery, NULL);
    if (rc != BT_ERROR_NONE) { printf("set cb failed rc=%d\n", rc); return 1; }

    rc = bt_adapter_start_device_discovery();
    printf("start discovery rc=%d\n", rc);
    fflush(stdout);
    if (rc != BT_ERROR_NONE) {
        bt_adapter_unset_device_discovery_state_changed_cb();
        return 1;
    }

    loop = g_main_loop_new(NULL, FALSE);
    g_timeout_add((guint)(seconds * 1000), on_scan_timeout, NULL);
    g_main_loop_run(loop);
    g_main_loop_unref(loop);
    loop = NULL;

    if (!finished) {
        rc = bt_adapter_stop_device_discovery();
        printf("stop discovery rc=%d\n", rc);
    }
    bt_adapter_unset_device_discovery_state_changed_cb();
    printf("scan done: %d device(s)\n", n_found);
    return 0;
}

static int bond_state(const char *addr, int *bonded, int *connected)
{
    bt_device_info_s *d = NULL;
    *bonded = *connected = 0;
    if (bt_adapter_get_bonded_device_info(addr, &d) != BT_ERROR_NONE || !d) return 0;
    *bonded = d->is_bonded ? 1 : 0;
    *connected = d->is_connected ? 1 : 0;
    if (d->remote_name && d->remote_name[0]) printf("name: %s\n", d->remote_name);
    bt_adapter_free_device_info(d);
    return 1;
}

static int cmd_bond(const char *addr)
{
    int rc = bt_device_create_bond(addr);
    printf("create bond %s rc=%d\n", addr, rc);
    fflush(stdout);
    if (rc != BT_ERROR_NONE) return 1;

    /* The bond lands on the phone's confirmation, so wait rather than assume. */
    for (int i = 0; i < 120; i++) {
        int b = 0, c = 0;
        if (bond_state(addr, &b, &c) && b) {
            printf("BONDED %s connected=%d (after %d.%ds)\n", addr, c, i / 2, (i % 2) * 5);
            fflush(stdout);
            return 0;
        }
        usleep(500 * 1000);
    }
    printf("no bond after 60s -- the phone did not confirm (check its screen)\n");
    return 1;
}

static int cmd_unbond(const char *addr)
{
    int rc = bt_device_destroy_bond(addr);
    printf("destroy bond %s rc=%d\n", addr, rc);
    return rc == BT_ERROR_NONE ? 0 : 1;
}

int main(int argc, char *argv[])
{
    const char *cmd = argc > 1 ? argv[1] : "status";

    int rc = bt_initialize();
    if (rc != BT_ERROR_NONE) {
        printf("bt_initialize failed rc=%d\n", rc);
        return 1;
    }

    int out = 0;
    if (!strcmp(cmd, "status")) {
        out = cmd_status();
    } else if (!strcmp(cmd, "scan")) {
        out = cmd_scan(argc > 2 ? atoi(argv[2]) : 12);
    } else if (!strcmp(cmd, "bond") && argc > 2) {
        out = cmd_bond(argv[2]);
    } else if (!strcmp(cmd, "unbond") && argc > 2) {
        out = cmd_unbond(argv[2]);
    } else {
        printf("usage: btcl {status|scan [secs]|bond <addr>|unbond <addr>}\n");
        out = 2;
    }

    bt_deinitialize();
    return out;
}
