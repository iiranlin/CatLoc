#ifndef WLOC_MITM_H
#define WLOC_MITM_H

#ifdef __cplusplus
extern "C" {
#endif

int wloc_mitm_start(int port, const char *log_path);
void wloc_mitm_stop(void);
void wloc_mitm_set_target(int enabled, double latitude, double longitude,
                          double horizontal_accuracy, double vertical_accuracy,
                          double altitude);

#ifdef __cplusplus
}
#endif

#endif
