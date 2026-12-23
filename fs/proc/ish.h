#include <stdint.h>
#include <sys/types.h>
#include <stddef.h>
#include <stdbool.h>

struct user_default_key {
    char *name;
    char *underlying_name;
};

extern char **(*get_all_defaults_keys)(void);
extern char *(*get_friendly_name)(const char *name);
extern char *(*get_underlying_name)(const char *name);
extern bool (*get_user_default)(const char *name, char **buffer, size_t *size);
extern bool (*set_user_default)(const char *name, char *buffer, size_t size);
extern bool (*remove_user_default)(const char *name);
extern char *(*get_documents_directory)(void);

// Optional iOS host callbacks. The current task supplies the job identity.
extern ssize_t (*ish_script_read)(uint64_t job, void *buf, size_t count, off_t off);
extern ssize_t (*ish_script_write)(uint64_t job, const void *buf, size_t count);
extern void (*ish_script_done)(uint64_t job, int status);
void ish_shell_complete(int status);
