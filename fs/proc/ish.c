#include "fs/proc.h"
#include "fs/tty.h"
#include "kernel/task.h"
#include "fs/proc/ish.h"
#include "kernel/errno.h"
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

const char *proc_ish_version = "";
char **(*get_all_defaults_keys)(void);
char *(*get_friendly_name)(const char *name);
char *(*get_underlying_name)(const char *name);
bool (*get_user_default)(const char *name, char **buffer, size_t *size);
bool (*set_user_default)(const char *name, char *buffer, size_t size);
bool (*remove_user_default)(const char *name);
char *(*get_documents_directory)(void);

static int proc_ish_show_colors(struct proc_entry *UNUSED(entry), struct proc_data *buf) {
    proc_printf(buf,
                "\x1B[30m" "iSH" "\x1B[39m "
                "\x1B[31m" "iSH" "\x1B[39m "
                "\x1B[32m" "iSH" "\x1B[39m "
                "\x1B[33m" "iSH" "\x1B[39m "
                "\x1B[34m" "iSH" "\x1B[39m "
                "\x1B[35m" "iSH" "\x1B[39m "
                "\x1B[36m" "iSH" "\x1B[39m "
                "\x1B[37m" "iSH" "\x1B[39m" "\n\x1B[7m"
                "\x1B[40m" "iSH" "\x1B[39m "
                "\x1B[41m" "iSH" "\x1B[39m "
                "\x1B[42m" "iSH" "\x1B[39m "
                "\x1B[43m" "iSH" "\x1B[39m "
                "\x1B[44m" "iSH" "\x1B[39m "
                "\x1B[45m" "iSH" "\x1B[39m "
                "\x1B[46m" "iSH" "\x1B[39m "
                "\x1B[47m" "iSH" "\x1B[39m" "\x1B[0m\x1B[1m\n"
                "\x1B[90m" "iSH" "\x1B[39m "
                "\x1B[91m" "iSH" "\x1B[39m "
                "\x1B[92m" "iSH" "\x1B[39m "
                "\x1B[93m" "iSH" "\x1B[39m "
                "\x1B[94m" "iSH" "\x1B[39m "
                "\x1B[95m" "iSH" "\x1B[39m "
                "\x1B[96m" "iSH" "\x1B[39m "
                "\x1B[97m" "iSH" "\x1B[39m" "\n\x1B[7m"
                "\x1B[100m" "iSH" "\x1B[39m "
                "\x1B[101m" "iSH" "\x1B[39m "
                "\x1B[102m" "iSH" "\x1B[39m "
                "\x1B[103m" "iSH" "\x1B[39m "
                "\x1B[104m" "iSH" "\x1B[39m "
                "\x1B[105m" "iSH" "\x1B[39m "
                "\x1B[106m" "iSH" "\x1B[39m "
                "\x1B[107m" "iSH" "\x1B[39m" "\x1B[0m\n"
                );
    return 0;
}

static int proc_ish_show_documents(struct proc_entry *UNUSED(entry), struct proc_data *buf) {
    if (get_documents_directory == NULL) {
        proc_printf(buf, "\n");
        return 0;
    }
    char *directory = get_documents_directory();
    proc_printf(buf, "%s\n", directory);
    free(directory);
    return 0;
}

static void proc_ish_defaults_getname(struct proc_entry *entry, char *buf) {
    strcpy(buf, entry->name);
}

static int proc_ish_defaults_readlink(struct proc_entry *entry, char *buf) {
    char *name = get_underlying_name(entry->name);
    sprintf(buf, "../.defaults/%s", name);
    free(name);
    return 0;
}

static int proc_ish_underlying_defaults_show(struct proc_entry *entry, struct proc_data *data) {
    size_t size;
    char *buffer;
    if (get_user_default == NULL || !get_user_default(entry->name, &buffer, &size))
        return _EIO;
    proc_buf_append(data, buffer, size);
    free(buffer);
    return 0;
}

static int proc_ish_underlying_defaults_update(struct proc_entry *entry, struct proc_data *data) {
    if (set_user_default == NULL || !set_user_default(entry->name, data->data, data->size))
        return _EIO;
    return 0;
}

static int proc_ish_underlying_defaults_unlink(struct proc_entry *entry) {
    return (remove_user_default != NULL && remove_user_default(entry->name)) ? 0 : _EIO;
}

static int proc_ish_defaults_unlink(struct proc_entry *entry) {
    char *name = get_underlying_name(entry->name);
    int err = remove_user_default(name) ? 0 : _EIO;
    free(name);
    return err;
}

struct proc_dir_entry proc_ish_underlying_defaults_fd = { NULL,
    .getname = proc_ish_defaults_getname,
    .show = proc_ish_underlying_defaults_show,
    .update = proc_ish_underlying_defaults_update,
    .unlink = proc_ish_underlying_defaults_unlink,
};
struct proc_dir_entry proc_ish_defaults_fd = { NULL, S_IFLNK,
    .getname = proc_ish_defaults_getname,
    .readlink = proc_ish_defaults_readlink,
    .unlink = proc_ish_defaults_unlink,
};

static void get_child_names(struct proc_entry *entry, unsigned long index) {
    if (index == 0 || entry->child_names == NULL) {
        if (entry->child_names != NULL)
            free_string_array(entry->child_names);
        if (get_all_defaults_keys == NULL) {
            entry->child_names = NULL;
        } else {
            entry->child_names = get_all_defaults_keys();
        }
    }
}

static bool proc_ish_underlying_defaults_readdir(struct proc_entry *entry, unsigned long *index, struct proc_entry *next_entry) {
    get_child_names(entry, *index);
    if (entry->child_names == NULL || entry->child_names[*index] == NULL)
        return false;
    next_entry->meta = &proc_ish_underlying_defaults_fd;
    next_entry->name = strdup(entry->child_names[*index]);
    (*index)++;
    return true;
}

static bool proc_ish_defaults_readdir(struct proc_entry *entry, unsigned long *index, struct proc_entry *next_entry) {
    get_child_names(entry, *index);
    char *friendly_name;
    do {
        const char *name = NULL;
        if (entry->child_names != NULL) {
            name = entry->child_names[*index];
        }
        if (name == NULL)
            return false;
        friendly_name = get_friendly_name(name);
        (*index)++;
    } while (friendly_name == NULL);
    next_entry->meta = &proc_ish_defaults_fd;
    next_entry->name = friendly_name;
    return true;
}

static int proc_ish_show_version(struct proc_entry *UNUSED(entry), struct proc_data *buf) {
    proc_printf(buf, "%s\n", proc_ish_version);
    return 0;
}

ssize_t (*ish_script_read)(uint64_t job, void *buf, size_t count, off_t off);
ssize_t (*ish_script_write)(uint64_t job, const void *buf, size_t count);
void (*ish_script_done)(uint64_t job, int status);

// ENV is sourced once by the default interactive Alpine login shell. Mark
// PS1 with OSC 133 A, leaving secondary prompts and the user's files alone.
static int show_interactive(struct proc_entry *UNUSED(entry), struct proc_data *buf) {
    proc_printf(buf, "unset ENV\n");
    if (!ish_script_read || (strcmp(current->comm, "ash") && strcmp(current->comm, "sh")))
        return 0;
    lock(&pids_lock);
    struct tty *tty = current->group->tty;
    if (tty) {
        lock(&tty->lock);
        if (!tty->shell_pid && tty->fg_group == current->pid &&
                (current->pid == tty->session ||
                 (current->parent && current->parent->pid == tty->session))) {
            tty->shell_pid = current->pid;
        }
        if (tty->shell_pid == current->pid)
            proc_printf(buf, "PS1='\\[\\e]133;A\\a\\]'\"$PS1\"\n");
        unlock(&tty->lock);
    }
    unlock(&pids_lock);
    return 0;
}

static int show_run(struct proc_entry *UNUSED(entry), struct proc_data *buf) {
    if (current->job_shell && current->job_id)
        proc_printf(buf, ". /proc/ish/script </dev/null >/proc/ish/output 2>&1\n"
                         "command printf '%%d' \"$?\" >/proc/ish/status\n");
    return 0;
}

static int show_empty(struct proc_entry *UNUSED(entry), struct proc_data *UNUSED(buf)) {
    return 0;
}

static ssize_t read_script(struct proc_entry *UNUSED(entry), struct proc_data *buf, off_t off) {
    if (!current->job_shell || !current->job_id || !ish_script_read)
        return _EPERM;
    return ish_script_read(current->job_id, buf->data, buf->size, off);
}

static ssize_t write_output(struct proc_entry *UNUSED(entry), struct proc_data *buf, off_t UNUSED(off)) {
    if (!current->job_id || !ish_script_write)
        return _EPERM;
    return ish_script_write(current->job_id, buf->data, buf->size);
}

void ish_shell_complete(int status) {
    lock(&pids_lock);
    uint64_t job = current->job_id;
    current->job_id = 0;
    current->job_shell = current->job_cancelled = false;
    unlock(&pids_lock);
    if (job && ish_script_done)
        ish_script_done(job, status << 8);
}

static ssize_t write_status(struct proc_entry *UNUSED(entry), struct proc_data *buf, off_t UNUSED(off)) {
    if (!current->job_shell || !current->job_id || !buf->size || buf->size > 3)
        return _EPERM;
    int status = 0;
    for (size_t i = 0; i < buf->size; i++) {
        if (buf->data[i] < '0' || buf->data[i] > '9')
            return _EINVAL;
        status = status * 10 + buf->data[i] - '0';
    }
    if (status > 255)
        return _EINVAL;
    ish_shell_complete(status);
    return buf->size;
}

struct proc_children proc_ish_children = PROC_CHILDREN({
    {"interactive", 0400, .show = show_interactive},
    {"run", 0400, .show = show_run},
    {"script", 0400, .show = show_empty, .pread = read_script},
    {"output", 0200, .show = show_empty, .pwrite = write_output},
    {"status", 0200, .show = show_empty, .pwrite = write_status},
    {"colors", .show = proc_ish_show_colors},
    {".defaults", S_IFDIR, .readdir = proc_ish_underlying_defaults_readdir},
    {"defaults", S_IFDIR, .readdir = proc_ish_defaults_readdir},
    {"documents", .show = proc_ish_show_documents},
    {"version", .show = proc_ish_show_version},
});
