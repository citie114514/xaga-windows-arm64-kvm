/*
 * vtcpbridge.c — TCP ↔ UNIX socket 中继
 *
 * vtest（venus 测试传输）只支持 AF_UNIX。VM 里的 guest 无法直接连宿主机的
 * unix socket，所以在宿主侧开一个 TCP 端口，把连接转发到 vtest 的 socket。
 *
 * 用法：vtcpbridge <tcp_port> <unix_socket_path>
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <signal.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>

static int connect_unix(const char *path)
{
   struct sockaddr_un un;
   int fd = socket(AF_UNIX, SOCK_STREAM, 0);
   if (fd < 0)
      return -1;
   memset(&un, 0, sizeof(un));
   un.sun_family = AF_UNIX;
   snprintf(un.sun_path, sizeof(un.sun_path), "%s", path);
   if (connect(fd, (struct sockaddr *)&un, sizeof(un)) < 0) {
      close(fd);
      return -1;
   }
   return fd;
}

static void pump(int a, int b)
{
   struct pollfd pfd[2];
   char buf[65536];

   pfd[0].fd = a; pfd[0].events = POLLIN;
   pfd[1].fd = b; pfd[1].events = POLLIN;

   for (;;) {
      int n = poll(pfd, 2, -1);
      if (n < 0) {
         if (errno == EINTR)
            continue;
         break;
      }
      for (int i = 0; i < 2; i++) {
         if (!(pfd[i].revents & (POLLIN | POLLHUP | POLLERR)))
            continue;
         int src = pfd[i].fd, dst = (i == 0) ? pfd[1].fd : pfd[0].fd;
         ssize_t got = read(src, buf, sizeof(buf));
         if (got <= 0)
            return;
         ssize_t off = 0;
         while (off < got) {
            ssize_t put = write(dst, buf + off, (size_t)(got - off));
            if (put <= 0)
               return;
            off += put;
         }
      }
   }
}

int main(int argc, char **argv)
{
   if (argc < 3) {
      fprintf(stderr, "usage: %s <tcp_port> <unix_socket_path>\n", argv[0]);
      return 2;
   }
   int port = atoi(argv[1]);
   const char *spath = argv[2];

   signal(SIGCHLD, SIG_IGN);
   signal(SIGPIPE, SIG_IGN);

   int ls = socket(AF_INET, SOCK_STREAM, 0);
   if (ls < 0) { perror("socket"); return 1; }
   int one = 1;
   setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));

   struct sockaddr_in addr;
   memset(&addr, 0, sizeof(addr));
   addr.sin_family = AF_INET;
   addr.sin_addr.s_addr = htonl(INADDR_ANY);
   addr.sin_port = htons((unsigned short)port);

   if (bind(ls, (struct sockaddr *)&addr, sizeof(addr)) < 0) { perror("bind"); return 1; }
   if (listen(ls, 8) < 0) { perror("listen"); return 1; }

   printf("vtcpbridge: listening on 0.0.0.0:%d -> %s\n", port, spath);
   fflush(stdout);

   for (;;) {
      int c = accept(ls, NULL, NULL);
      if (c < 0) {
         if (errno == EINTR)
            continue;
         perror("accept");
         break;
      }
      setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));

      pid_t pid = fork();
      if (pid == 0) {
         close(ls);
         int u = connect_unix(spath);
         if (u < 0) {
            fprintf(stderr, "vtcpbridge: connect %s failed: %s\n", spath, strerror(errno));
            _exit(1);
         }
         pump(c, u);
         close(c);
         close(u);
         _exit(0);
      }
      close(c);
   }
   return 0;
}
