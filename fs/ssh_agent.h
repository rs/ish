#ifndef ISH_FS_SSH_AGENT_H
#define ISH_FS_SSH_AGENT_H

#include <stdbool.h>

// Connect here to request an identity signature from the iOS SSH agent.
#define ISH_SSH_AUTH_SOCK "/dev/ish-ssh-agent"

// Set once during iOS app startup, before guest tasks are started. Returning
// true transfers ownership of fd to the callback. Returning false leaves fd
// owned by the kernel, which closes it.
extern bool (*ish_ssh_agent_accept)(int fd);

#endif
