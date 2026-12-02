/*
 * Stand-in for polkit-agent-helper-1 inside the GNOME 42 session sandbox (bind-mounted over
 * /usr/libexec/polkit-agent-helper-1 by nano-gnome42). Setuid cannot work in the sandbox
 * (no_new_privs), so this forwards the helper conversation to the host's real helper through
 * /run/nano-polkit-helper.sock (nano-polkit-helper-bridge): sends "IDENTITY\n", then relays
 * stdin -> socket and socket -> stdout until the host helper closes the connection.
 * Built inside /opt/jammy:  gcc -O2 -o polkit-agent-helper-1 polkit-helper-client.c
 */
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	struct sockaddr_un a = { .sun_family = AF_UNIX, .sun_path = "/run/nano-polkit-helper.sock" };
	char buf[4096];
	int s, in_open = 1;

	if (argc < 2) { fprintf(stderr, "usage: polkit-agent-helper-1 USER\n"); return 1; }
	s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (s < 0 || connect(s, (struct sockaddr *)&a, sizeof(a)) < 0) {
		perror("polkit-agent-helper-1 (nano bridge): connect");
		printf("FAILURE\n"); fflush(stdout);
		return 1;
	}
	if (dprintf(s, "%s\n", argv[1]) < 0) return 1;
	for (;;) {
		struct pollfd p[2] = { { s, POLLIN, 0 }, { 0, POLLIN, 0 } };
		if (poll(p, in_open ? 2 : 1, -1) < 0) return 1;
		if (p[0].revents) {
			ssize_t n = read(s, buf, sizeof(buf));
			if (n <= 0) return 0;
			if (write(1, buf, (size_t)n) != n) return 1;
		}
		if (in_open && p[1].revents) {
			ssize_t n = read(0, buf, sizeof(buf));
			if (n <= 0) { shutdown(s, SHUT_WR); in_open = 0; continue; }
			if (write(s, buf, (size_t)n) != n) return 1;
		}
	}
}
