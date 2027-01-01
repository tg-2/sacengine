// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// A ZeroTier node for the browser: the ZeroTier core and lwIP (both from libzt) in one thread, with the sockets that zerotier.js needs.
// zerotier-worker.js runs it and carries the packets, which are encrypted between the players, to a relay (browsers cannot send UDP).
#include "node/Node.hpp"
#include "node/InetAddress.hpp"
#include "node/MAC.hpp"
#include "node/MulticastGroup.hpp"
#include <algorithm>
#include <deque>
#include <fcntl.h>
#include <map>
#include <string>
#include <time.h>
#include <unistd.h>
extern "C" {
#include "lwip/etharp.h"
#include "lwip/init.h"
#include "lwip/netif.h"
#include "lwip/tcp.h"
#include "lwip/timeouts.h"
#include "lwip/udp.h"
}
#include "netif/ethernet.h"

#define IMPORT(name) __attribute__((import_module("zt"), import_name(#name))) extern "C"
#define EXPORT(name) extern "C" __attribute__((export_name(#name)))
// (addresses and ports: 32 bits as in memory, 16 bits as a number)
IMPORT(wire) void js_wire(uint32_t ip, int port, const void *data, int size);
IMPORT(state_put) void js_statePut(int type, uint64_t id, const void *data, int size); // (-1: delete it)
IMPORT(state_get) int js_stateGet(int type, uint64_t id, void *data, int maxSize); // (size, -1: there is none)
IMPORT(online) void js_online(int online);
IMPORT(network) void js_network(int status, uint32_t ip, int prefix, int mtu, int broadcast); // (ip 0: none)
IMPORT(connected) void js_connected(int id);
IMPORT(accepted) void js_accepted(int listener, int id, uint32_t ip, int port);
IMPORT(received) void js_received(int id, const void *data, int size);
IMPORT(datagram) void js_datagram(int id, uint32_t ip, int port, const void *data, int size);
IMPORT(written) void js_written(int id, int size); // (this much is not waiting in the socket anymore)
IMPORT(closed) void js_closed(int id, int error); // (0: by the other side)

extern "C" int zt_random_open(const char *, int, ...) { return 3; }
extern "C" ptrdiff_t zt_random_read(int, void *data, size_t size) {
	for (size_t i = 0; i < size; i += 256) if (getentropy((char *)data + i, std::min<size_t>(256, size - i))) return -1;
	return (ptrdiff_t)size;
}
static int64_t milliseconds(clockid_t clock) {
	timespec t;
	clock_gettime(clock, &t);
	return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}
static int64_t now() { return milliseconds(CLOCK_REALTIME); }
extern "C" u32_t sys_now() { return (u32_t)milliseconds(CLOCK_MONOTONIC); }

using namespace ZeroTier;
static ZT_Node *node = nullptr;
static uint64_t networkId = 0;
static volatile int64_t deadline = 0;
static netif interface;
static bool hasAddress = false;
static uint32_t address = 0, netmask = 0;
static MulticastGroup addressGroup;
static std::deque<std::string> frames; // (they arrive while the core is busy)

// ---- sockets ----
struct Socket {
	int id = 0;
	tcp_pcb *tcp = nullptr;
	udp_pcb *udp = nullptr;
	std::string output; // (does not fit into the send buffer of lwIP yet)
	size_t unread = 0; // (received, but the engine has not taken it yet: the window stays smaller)
	bool open = false, closing = false;
};
static std::map<int, Socket> sockets;
static const size_t maxSockets = 512;
static const int firstAccepted = 1 << 20; // (the engine chooses the other numbers)
static int nextAccepted = firstAccepted;

static Socket *find(int id) {
	auto s = sockets.find(id);
	return s == sockets.end() ? nullptr : &s->second;
}
static void forget(Socket &socket) { // (lwIP goes on alone, e.g. until everything has arrived)
	if (socket.tcp) {
		tcp_arg(socket.tcp, nullptr);
		if (socket.tcp->state != LISTEN) {
			tcp_recv(socket.tcp, nullptr);
			tcp_sent(socket.tcp, nullptr);
			tcp_err(socket.tcp, nullptr);
		}
	}
	sockets.erase(socket.id);
}
static void finish(Socket &socket) {
	tcp_pcb *tcp = socket.tcp;
	while (socket.unread) { // (otherwise lwIP resets the connection, and what was sent last can get lost)
		u16_t size = (u16_t)std::min<size_t>(socket.unread, 0xffff);
		tcp_recved(tcp, size);
		socket.unread -= size;
	}
	forget(socket);
	if (tcp_close(tcp) != ERR_OK) tcp_abort(tcp);
}
static void flush(Socket &socket) {
	size_t done = 0;
	while (done < socket.output.size()) {
		u16_t size = (u16_t)std::min<size_t>({socket.output.size() - done, tcp_sndbuf(socket.tcp), 0x8000});
		if (!size || tcp_write(socket.tcp, socket.output.data() + done, size, TCP_WRITE_FLAG_COPY) != ERR_OK) break;
		done += size;
	}
	if (done) {
		socket.output.erase(0, done);
		tcp_output(socket.tcp);
		if (!socket.closing) js_written(socket.id, (int)done);
	}
}
static void onError(void *arg, err_t error) { // (lwIP has already freed the pcb)
	Socket *socket = find((int)(intptr_t)arg);
	if (!socket) return;
	socket->tcp = nullptr;
	bool closing = socket->closing;
	int id = socket->id;
	sockets.erase(id);
	if (!closing) js_closed(id, error);
}
static err_t onReceive(void *arg, tcp_pcb *tcp, pbuf *data, err_t) {
	Socket *socket = find((int)(intptr_t)arg);
	if (!data) {
		if (socket && !socket->closing) js_closed(socket->id, 0);
		return ERR_OK;
	}
	if (socket && !socket->closing) {
		for (pbuf *p = data; p; p = p->next) js_received(socket->id, p->payload, p->len);
		socket->unread += data->tot_len;
	} else tcp_recved(tcp, data->tot_len);
	pbuf_free(data);
	return ERR_OK;
}
static err_t onSent(void *arg, tcp_pcb *, u16_t) {
	Socket *socket = find((int)(intptr_t)arg);
	if (!socket) return ERR_OK;
	flush(*socket);
	if (socket->closing && socket->output.empty()) finish(*socket);
	return ERR_OK;
}
static void use(Socket &socket, tcp_pcb *tcp) {
	socket.tcp = tcp;
	tcp_arg(tcp, (void *)(intptr_t)socket.id);
	tcp_err(tcp, onError);
	tcp_recv(tcp, onReceive);
	tcp_sent(tcp, onSent);
	tcp_nagle_disable(tcp);
	ip_set_option(tcp, SOF_KEEPALIVE); // (as network.d)
	tcp->keep_idle = 5000;
	tcp->keep_intvl = 1000;
}
static err_t onConnected(void *arg, tcp_pcb *, err_t) {
	if (Socket *socket = find((int)(intptr_t)arg)) {
		socket->open = true;
		js_connected(socket->id);
		flush(*socket);
	}
	return ERR_OK;
}
static err_t onAccept(void *arg, tcp_pcb *tcp, err_t error) {
	Socket *listener = find((int)(intptr_t)arg);
	if (error != ERR_OK || !tcp) return ERR_VAL;
	if (!listener || sockets.size() >= maxSockets) {
		tcp_abort(tcp);
		return ERR_ABRT;
	}
	int id = nextAccepted++, from = listener->id;
	Socket &socket = sockets[id];
	socket.id = id;
	socket.open = true;
	use(socket, tcp);
	js_accepted(from, id, ip_2_ip4(&tcp->remote_ip)->addr, tcp->remote_port);
	return ERR_OK;
}
static void onDatagram(void *arg, udp_pcb *, pbuf *data, const ip_addr_t *from, u16_t port) {
	std::string all(data->tot_len, 0);
	pbuf_copy_partial(data, &all[0], data->tot_len, 0);
	pbuf_free(data);
	js_datagram((int)(intptr_t)arg, ip_2_ip4(from)->addr, port, all.data(), (int)all.size());
}

// ---- virtual network card ----
static err_t sendFrame(netif *, pbuf *p) {
	std::string frame(p->tot_len, 0);
	pbuf_copy_partial(p, &frame[0], p->tot_len, 0);
	if (frame.size() < 14 || !node) return ERR_IF;
	MAC to(frame.data(), 6), from(frame.data() + 6, 6);
	unsigned int type = (uint8_t)frame[12] << 8 | (uint8_t)frame[13];
	ZT_Node_processVirtualNetworkFrame(node, nullptr, now(), networkId, from.toInt(), to.toInt(), type, 0, frame.data() + 14, (unsigned int)frame.size() - 14, &deadline);
	return ERR_OK;
}
struct Wanted {
	int status = -1, prefix = 0, broadcast = 0; // (-1: not in the network)
	uint32_t address = 0, netmask = 0;
	uint64_t mac = 0;
	unsigned int mtu = 0;
};
static Wanted wanted; // (what the core has told last)
static bool configChanged = false, renewing = false;
static uint64_t mac = 0;
static err_t initInterface(netif *n) {
	n->name[0] = 'z'; n->name[1] = 't';
	n->hwaddr_len = 6;
	MAC(mac).copyTo(n->hwaddr, 6);
	n->mtu = (u16_t)std::min<unsigned int>(LWIP_MTU, wanted.mtu);
	n->output = etharp_output;
	n->linkoutput = sendFrame;
	n->flags = NETIF_FLAG_BROADCAST | NETIF_FLAG_ETHARP | NETIF_FLAG_ETHERNET | NETIF_FLAG_LINK_UP;
	return ERR_OK;
}
static void configure() {
	if (!configChanged) return;
	configChanged = false;
	if (hasAddress && (wanted.address != address || wanted.netmask != netmask || wanted.mac != mac)) {
		hasAddress = false;
		netif_remove(&interface);
	}
	if (wanted.address && !hasAddress) {
		address = wanted.address;
		netmask = wanted.netmask;
		mac = wanted.mac;
		ip4_addr_t ip, mask, gateway;
		ip.addr = address; mask.addr = netmask; gateway.addr = 0;
		memset(&interface, 0, sizeof(interface));
		netif_add(&interface, &ip, &mask, &gateway, nullptr, initInterface, ethernet_input);
		netif_set_default(&interface);
		netif_set_up(&interface);
		hasAddress = true;
	}
	if (hasAddress) { // ARP: other players look for this address in its own multicast group
		InetAddress own(&address, 4, 0);
		auto group = MulticastGroup::deriveMulticastGroupForAddressResolution(own);
		if (!(group == addressGroup)) {
			if (addressGroup.mac()) ZT_Node_multicastUnsubscribe(node, networkId, addressGroup.mac().toInt(), addressGroup.adi());
			ZT_Node_multicastSubscribe(node, nullptr, networkId, group.mac().toInt(), group.adi());
			addressGroup = group;
		}
	}
	if (hasAddress) interface.mtu = (u16_t)std::min<unsigned int>(LWIP_MTU, wanted.mtu);
	js_network(wanted.status, hasAddress ? address : 0, wanted.prefix, (int)wanted.mtu, wanted.broadcast);
}
static void deliverFrames() {
	configure();
	while (!frames.empty()) {
		std::string frame = std::move(frames.front());
		frames.pop_front();
		if (!hasAddress) continue;
		pbuf *p = pbuf_alloc(PBUF_RAW, (u16_t)frame.size(), PBUF_RAM);
		if (!p) continue;
		pbuf_take(p, frame.data(), (u16_t)frame.size());
		if (interface.input(p, &interface) != ERR_OK) pbuf_free(p);
	}
}

// ---- callbacks of the core ----
static void statePut(ZT_Node *, void *, void *, ZT_StateObjectType type, const uint64_t id[2], const void *data, int size) { js_statePut(type, id[0], data, size); }
static int stateGet(ZT_Node *, void *, void *, ZT_StateObjectType type, const uint64_t id[2], void *data, unsigned int maxSize) { return js_stateGet(type, id[0], data, (int)maxSize); }
static int wireSend(ZT_Node *, void *, void *, int64_t, const sockaddr_storage *to, const void *data, unsigned int size, unsigned int) {
	if (to->ss_family != AF_INET) return -1; // (the protocol of the relay is for IPv4)
	auto address = (const sockaddr_in *)to;
	js_wire(address->sin_addr.s_addr, ntohs(address->sin_port), data, (int)size);
	return 0;
}
static void frameReceived(ZT_Node *, void *, void *, uint64_t, void **, uint64_t from, uint64_t to, unsigned int type, unsigned int, const void *data, unsigned int size) {
	if (type != 0x800 && type != 0x806 || size > ZT_MAX_MTU || frames.size() >= 4096) return; // (IPv4 and ARP)
	std::string frame(14 + size, 0);
	MAC(to).copyTo(&frame[0], 6);
	MAC(from).copyTo(&frame[6], 6);
	frame[12] = (char)(type >> 8); frame[13] = (char)type;
	memcpy(&frame[14], data, size);
	frames.push_back(std::move(frame));
}
static int networkConfig(ZT_Node *, void *, void *, uint64_t, void **, ZT_VirtualNetworkConfigOperation operation, const ZT_VirtualNetworkConfig *config) {
	// (the core has locked its networks, so lwIP must not send anything now, see configure)
	if (renewing) return 0;
	wanted = Wanted();
	configChanged = true;
	if (operation == ZT_VIRTUAL_NETWORK_CONFIG_OPERATION_DOWN || operation == ZT_VIRTUAL_NETWORK_CONFIG_OPERATION_DESTROY) return 0;
	wanted.status = config->status;
	wanted.mac = config->mac;
	wanted.mtu = config->mtu;
	wanted.broadcast = config->broadcastEnabled;
	for (unsigned int i = 0; i < config->assignedAddressCount; i++) {
		auto assigned = reinterpret_cast<const InetAddress *>(&config->assignedAddresses[i]);
		if (!assigned->isV4()) continue;
		InetAddress mask = assigned->netmask();
		memcpy(&wanted.address, assigned->rawIpData(), 4);
		memcpy(&wanted.netmask, mask.rawIpData(), 4);
		wanted.prefix = (int)assigned->netmaskBits();
		break;
	}
	return 0;
}
static void onEvent(ZT_Node *, void *, void *, ZT_Event event, const void *) {
	if (event == ZT_EVENT_ONLINE) js_online(1);
	else if (event == ZT_EVENT_OFFLINE || event == ZT_EVENT_DOWN) js_online(0);
	else if (event == ZT_EVENT_FATAL_ERROR_IDENTITY_COLLISION) js_online(-1);
}
static int pathCheck(ZT_Node *, void *, void *, uint64_t, int64_t, const sockaddr_storage *to) {
	if (to->ss_family != AF_INET) return 0;
	uint32_t ip = ((const sockaddr_in *)to)->sin_addr.s_addr;
	return !(hasAddress && (ip & netmask) == (address & netmask)); // (no ZeroTier over ZeroTier)
}

// ---- called by zerotier-worker.js ----
EXPORT(zt_alloc) void *zt_alloc(int size) { return malloc(size); }
EXPORT(zt_free) void zt_free(void *data) { free(data); }
static bool createNode() {
	ZT_Node_Callbacks callbacks = {};
	callbacks.statePutFunction = statePut;
	callbacks.stateGetFunction = stateGet;
	callbacks.wirePacketSendFunction = wireSend;
	callbacks.virtualNetworkFrameFunction = frameReceived;
	callbacks.virtualNetworkConfigFunction = networkConfig;
	callbacks.eventCallback = onEvent;
	callbacks.pathCheckFunction = pathCheck;
	deadline = 0;
	return ZT_Node_new(&node, nullptr, nullptr, &callbacks, now()) == ZT_RESULT_OK;
}
EXPORT(zt_start) uint64_t zt_start() { // (0: failed. A new identity takes some seconds)
	lwip_init();
	return createNode() ? ZT_Node_address(node) : 0;
}
EXPORT(zt_join) int zt_join(uint64_t id) {
	networkId = id;
	bool ok = ZT_Node_join(node, id, nullptr, nullptr) == ZT_RESULT_OK;
	configure();
	return ok;
}
// This node has another address on the relay. The core would use the old one for minutes (ZT_PEER_PATH_EXPIRATION) and it only notices
// changes of the IP address, so it starts again. The network card and the connections stay.
EXPORT(zt_renew) void zt_renew() {
	renewing = true;
	ZT_Node *old = node;
	node = nullptr;
	ZT_Node_delete(old);
	renewing = false;
	addressGroup = MulticastGroup();
	if (!createNode()) abort();
	if (networkId) zt_join(networkId);
}
EXPORT(zt_wire) void zt_wire(uint32_t ip, int port, const void *data, int size) { // (a packet has arrived through the relay)
	sockaddr_storage from = {};
	auto address = (sockaddr_in *)&from;
	address->sin_family = AF_INET;
	address->sin_addr.s_addr = ip;
	address->sin_port = htons((uint16_t)port);
	ZT_Node_processWirePacket(node, nullptr, now(), -1, &from, data, (unsigned int)size, &deadline);
	deliverFrames();
}
EXPORT(zt_step) void zt_step() {
	if (deadline <= now()) ZT_Node_processBackgroundTasks(node, nullptr, now(), &deadline);
	deliverFrames();
	sys_check_timeouts();
	netif_poll_all();
}
static Socket *create(int id) {
	if (sockets.size() >= maxSockets || find(id)) return nullptr;
	Socket &socket = sockets[id];
	socket.id = id;
	return &socket;
}
EXPORT(zt_connect) int zt_connect(int id, uint32_t ip, int port) {
	Socket *socket = create(id);
	if (!socket) return 0;
	use(*socket, tcp_new());
	ip_addr_t to;
	to.addr = ip;
	if (tcp_connect(socket->tcp, &to, (u16_t)port, onConnected) == ERR_OK) return 1;
	tcp_pcb *tcp = socket->tcp;
	forget(*socket);
	tcp_abort(tcp);
	return 0;
}
EXPORT(zt_listen) int zt_listen(int id, int port) {
	Socket *socket = create(id);
	if (!socket) return 0;
	tcp_pcb *tcp = tcp_new();
	ip_set_option(tcp, SOF_REUSEADDR);
	if (tcp_bind(tcp, IP_ADDR_ANY, (u16_t)port) == ERR_OK) if (tcp_pcb *listening = tcp_listen(tcp)) {
		socket->tcp = listening;
		tcp_arg(listening, (void *)(intptr_t)id);
		tcp_accept(listening, onAccept);
		return 1;
	}
	tcp_abort(tcp);
	sockets.erase(id);
	return 0;
}
EXPORT(zt_write) void zt_write(int id, const void *data, int size) {
	Socket *socket = find(id);
	if (!socket || !socket->tcp || socket->closing) return;
	socket->output.append((const char *)data, size);
	if (socket->open) flush(*socket);
}
EXPORT(zt_taken) void zt_taken(int id, int size) { // (by the engine)
	Socket *socket = find(id);
	if (!socket || !socket->tcp) return;
	for (size_t left = std::min<size_t>(size, socket->unread); left;) {
		u16_t part = (u16_t)std::min<size_t>(left, 0xffff);
		tcp_recved(socket->tcp, part);
		socket->unread -= part;
		left -= part;
	}
}
EXPORT(zt_udp) int zt_udp(int id, int port) { // (port 0: any)
	Socket *socket = create(id);
	if (!socket) return 0;
	socket->udp = udp_new();
	ip_set_option(socket->udp, SOF_REUSEADDR);
	ip_set_option(socket->udp, SOF_BROADCAST);
	if (udp_bind(socket->udp, IP_ADDR_ANY, (u16_t)port) != ERR_OK) {
		udp_remove(socket->udp);
		sockets.erase(id);
		return 0;
	}
	udp_recv(socket->udp, onDatagram, (void *)(intptr_t)id);
	return 1;
}
EXPORT(zt_send_to) void zt_send_to(int id, uint32_t ip, int port, const void *data, int size) {
	Socket *socket = find(id);
	if (!socket || !socket->udp || size > 0xffff - 28) return;
	pbuf *p = pbuf_alloc(PBUF_TRANSPORT, (u16_t)size, PBUF_RAM);
	if (!p) return;
	pbuf_take(p, data, (u16_t)size);
	ip_addr_t to;
	to.addr = ip;
	udp_sendto(socket->udp, p, &to, (u16_t)port);
	pbuf_free(p);
}
EXPORT(zt_close) void zt_close(int id) {
	Socket *socket = find(id);
	if (!socket || socket->closing) return;
	if (socket->udp) {
		udp_remove(socket->udp);
		sockets.erase(id);
	} else if (socket->tcp && socket->tcp->state == LISTEN) {
		tcp_pcb *tcp = socket->tcp;
		sockets.erase(id);
		tcp_close(tcp);
	} else if (socket->open && !socket->output.empty()) socket->closing = true; // (see onSent)
	else finish(*socket);
}
