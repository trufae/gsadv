#include <signal.h>

#ifdef _WIN32
#include <windows.h>
#include <tlhelp32.h>

// os.getppid() returns zero on Windows. Check the worker's actual parent.
static DWORD gsadv_parent_pid(void) {
	HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
	if (snapshot == INVALID_HANDLE_VALUE) return 0;
	PROCESSENTRY32 entry = { .dwSize = sizeof(entry) };
	DWORD parent = 0;
	for (BOOL ok = Process32First(snapshot, &entry); ok; ok = Process32Next(snapshot, &entry)) {
		if (entry.th32ProcessID == GetCurrentProcessId()) {
			parent = entry.th32ParentProcessID;
			break;
		}
	}
	CloseHandle(snapshot);
	return parent;
}
#endif

static volatile sig_atomic_t gsadv_agent_interrupted;

static void gsadv_agent_sigint(int signal_number) {
	(void)signal_number;
	gsadv_agent_interrupted = 1;
}

static int gsadv_agent_got_sigint(void) {
	return gsadv_agent_interrupted;
}
