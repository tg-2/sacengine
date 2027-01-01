// Included before everything else when the ZeroTier core is compiled for WebAssembly (see build-web.sh): stand-ins for the parts of
// the operating system that it mentions but does not need here (network cards, sockets, threads).
#pragma once
#include <cstddef>
#include <cstdint>
#include <endian.h>
#include <string>
#include <thread>
#define __UNIX_LIKE__
#define ZT_BINDER_HPP
#define ZT_PHY_HPP
#define ZT_OSUTILS_HPP
namespace ZeroTier {
	typedef void PhySocket;
	template<class T> struct Phy;
	struct Binder { bool getIfName(PhySocket *, char *, unsigned int) { return false; } }; // (only for bonds of several connections)
	struct OSUtils { // (only for the names of metrics, see prometheus/simpleapi.h)
		static std::string networkIDStr(uint64_t) { return ""; }
		static std::string nodeIDStr(uint64_t) { return ""; }
	};
}
namespace std {
	// Only used by Switch.cpp to answer frames that a node sends to itself, and IPv6 neighbor discovery: zerotier.cpp does neither.
	struct zt_no_thread { template<class F> zt_no_thread(F &&) {} void detach() {} };
}
#define thread zt_no_thread
// random numbers: from the browser instead of /dev/urandom
extern "C" int zt_random_open(const char *, int, ...);
extern "C" ptrdiff_t zt_random_read(int, void *, size_t);
