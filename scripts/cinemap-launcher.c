#include <mach-o/dyld.h>
#include <libgen.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* A Finder-compatible native launcher keeps every candidate child isolated. */
int main(int argc, char **argv) {
    char executable[PATH_MAX], target[PATH_MAX], data[PATH_MAX], config[PATH_MAX];
    uint32_t size = sizeof(executable);
    if (_NSGetExecutablePath(executable, &size) != 0) return 1;
    char *folder = dirname(executable);
    snprintf(target, sizeof(target), "%s/ClipSlots-bin", folder);
    snprintf(data, sizeof(data), "%s/../../../CandidateData", folder);
    snprintf(config, sizeof(config), "%s/config.toml", data);
    if (setenv("CLIPSLOTS_DATA_DIR", data, 1) ||
        setenv("CLIPSLOTS_CONFIG_PATH", config, 1)) return 1;
    if (argc == 2 && strcmp(argv[1], "--isolation-info") == 0) {
        printf("data=%s\nconfig=%s\n", data, config);
        return 0;
    }
    argv[0] = target;
    execv(target, argv);
    perror("ClipSlots Cinemap candidate launch");
    return 1;
}
