#include "fs/ssh_agent.h"

extern bool ish_test_ssh_agent_accept(int fd);

__attribute__((constructor)) static void install_test_agent(void) {
    ish_ssh_agent_accept = ish_test_ssh_agent_accept;
}
