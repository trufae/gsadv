#include <signal.h>

static volatile sig_atomic_t gsadv_agent_interrupted;

static void gsadv_agent_sigint(int signal_number) {
	(void)signal_number;
	gsadv_agent_interrupted = 1;
}

static int gsadv_agent_got_sigint(void) {
	return gsadv_agent_interrupted;
}
