// SPDX-License-Identifier: GPL-2.0
// Probe for the guest side of PVM's RDTSCP need: which CPU-number paths the
// guest offers and whether the vDSO getcpu works. Each probe runs in a child,
// so a #UD (SIGILL) in one does not hide the others.
#define _GNU_SOURCE
#include <cpuid.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

static void run(const char *name, void (*fn)(void)) {
	fflush(stdout);
	pid_t p = fork();
	if (p == 0) {
		fn();
		fflush(stdout);
		_exit(0);
	}
	int st = 0;
	waitpid(p, &st, 0);
	if (WIFSIGNALED(st))
		printf("GETCPU %-14s KILLED by signal %d\n", name, WTERMSIG(st));
}

static void p_vdso(void) {
	for (int i = 0; i < 1000; i++)
		if (sched_getcpu() < 0) {
			printf("GETCPU vdso           FAIL\n");
			return;
		}
	printf("GETCPU vdso           OK cpu=%d\n", sched_getcpu());
}

static void p_syscall(void) {
	unsigned cpu = 99, node = 99;
	long r = syscall(SYS_getcpu, &cpu, &node, NULL);
	printf("GETCPU syscall        %s cpu=%u\n", r == 0 ? "OK" : "FAIL", cpu);
}

static void p_rdtscp(void) {
	uint32_t lo, hi, aux;
	__asm__ volatile("rdtscp" : "=a"(lo), "=d"(hi), "=c"(aux));
	printf("GETCPU rdtscp-insn    OK aux=%u\n", aux);
}

int main(void) {
	unsigned a, b, c, d;
	__cpuid(0x80000001, a, b, c, d);
	int rdtscp = !!(d & (1u << 27));
	__cpuid_count(7, 0, a, b, c, d);
	int rdpid = !!(c & (1u << 22));
	__cpuid(0x40000000, a, b, c, d);
	char sig[13] = {0};
	*(unsigned *)&sig[0] = b;
	*(unsigned *)&sig[4] = c;
	*(unsigned *)&sig[8] = d;
	printf("GETCPU cpuid          rdtscp=%d rdpid=%d hv_sig=%s\n", rdtscp, rdpid, sig);
	run("vdso", p_vdso);
	run("syscall", p_syscall);
	run("rdtscp-insn", p_rdtscp);
	return 0;
}
