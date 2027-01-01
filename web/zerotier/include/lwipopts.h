// lwIP for ZeroTier in the browser: IPv4 with TCP and UDP, everything in one thread. The sizes are the ones of libzt, as this is what
// the other players use.
#pragma once
#define NO_SYS 1
#define SYS_LIGHTWEIGHT_PROT 0
#define LWIP_SOCKET 0
#define LWIP_NETCONN 0
#define LWIP_IPV6 0
#define LWIP_DHCP 0
#define LWIP_ICMP 1
#define LWIP_STATS 0
#define LWIP_PROVIDE_ERRNO 0
#define MEM_LIBC_MALLOC 1
#define MEMP_MEM_MALLOC 1
#define MEM_ALIGNMENT 8
#define PBUF_POOL_SIZE 1024
#define ARP_TABLE_SIZE 64
#define ARP_QUEUEING 1
#define IP_REASS_MAX_PBUFS 32
#define LWIP_NETIF_LOOPBACK 1 // (a player who joins the own game)
#define SO_REUSE 1
#define SO_REUSE_RXTOALL 1
#define LWIP_TCP_KEEPALIVE 1
#define TCP_LISTEN_BACKLOG 0 // (see accepted in zerotier.cpp)
#define LWIP_MTU 2800
#define TCP_MSS (LWIP_MTU - 40)
#define TCP_WND 0xffff0
#define LWIP_WND_SCALE 1
#define TCP_RCV_SCALE 4
#define TCP_WND_UPDATE_THRESHOLD (TCP_MSS * 4)
#define TCP_SND_BUF (64 * TCP_MSS)
#define TCP_SND_QUEUELEN (64 * (2 * (TCP_SND_BUF / TCP_MSS)))
#define TCP_SNDLOWAT (0xffff - (4 * TCP_MSS) - 1)
#define TCP_SNDQUEUELOWAT LWIP_MAX(((TCP_SND_QUEUELEN) / 2), 5)
#define LWIP_TCP_SACK_OUT 1
#define MEMP_NUM_SYS_TIMEOUT 32
