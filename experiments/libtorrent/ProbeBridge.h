#pragma once
#ifdef __cplusplus
extern "C" {
#endif
typedef void (*CVTorrentProbeEvent)(const char *json);
int cv_torrent_probe(const char *directory, CVTorrentProbeEvent event,
                     char **report, char **error);
void cv_torrent_probe_free(char *value);
#ifdef __cplusplus
}
#endif
